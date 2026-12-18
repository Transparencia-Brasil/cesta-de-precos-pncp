# Consolida as coletas de contratos, termos e resultados de Barra do Piraí,
# sem acessar a API. Depende das saídas de:
#   - extrai-barra-do-pirai.R      (outputs/contratacoes.csv, outputs/itens.csv)
#   - coleta-contratos.R           (outputs/coleta/contratos, outputs/coleta/termos)
#   - coleta-resultados.R do ETL   (outputs/coleta/resultados)
#
# Uso (a partir da raiz do projeto):
#   Rscript tasks/barra-do-pirai/src/consolida-contratos-resultados.R [AAAA-MM-DD]
#
# O argumento opcional é a data de referência para os vencimentos (padrão: hoje).

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(here)
})

args <- commandArgs(trailingOnly = TRUE)
DATA_REFERENCIA <- if (length(args) >= 1) as.Date(args[[1]]) else Sys.Date()
stopifnot(!is.na(DATA_REFERENCIA))

DIR_SAIDA <- here("tasks", "barra-do-pirai", "outputs")
DIR_COLETA <- file.path(DIR_SAIDA, "coleta")

le_texto <- function(path) {
  if (!file.exists(path)) stop("Arquivo não encontrado: ", path, call. = FALSE)
  read_csv(path, col_types = cols(.default = "c"), progress = FALSE)
}
num <- function(x) suppressWarnings(as.numeric(x))
col_ou_na <- function(df, col) if (col %in% names(df)) df[[col]] else rep(NA_character_, nrow(df))

contratacoes <- le_texto(file.path(DIR_SAIDA, "contratacoes.csv"))
itens <- le_texto(file.path(DIR_SAIDA, "itens.csv"))

# Termos -----------------------------------------------------------------------

path_termos <- file.path(DIR_COLETA, "termos", "dados.csv")
termos_brutos <- if (file.exists(path_termos)) le_texto(path_termos) else tibble(endpoint = character())

termos <- termos_brutos |>
  mutate(
    chave_contrato = sub(
      "^.*/orgaos/([0-9]+)/contratos/([0-9]+)/([0-9]+)/termos$", "\\1-\\2-\\3", endpoint
    )
  ) |>
  select(chave_contrato, any_of(c(
    "sequencialTermoContrato", "numeroTermoContrato", "tipoTermoContratoNome",
    "dataAssinatura", "dataPublicacaoPncp", "dataVigenciaInicio", "dataVigenciaFim",
    "prazoAditadoDias", "qualificacaoVigencia", "qualificacaoAcrescimoSupressao",
    "qualificacaoReajuste", "qualificacaoFornecedor", "valorAcrescido", "valorGlobal",
    "niFornecedor", "nomeRazaoSocialFornecedor", "objetoTermoContrato",
    "fundamentoLegal", "informativoObservacao", "endpoint"
  ))) |>
  arrange(chave_contrato, as.integer(sequencialTermoContrato))

# Vigência pelos termos. `qualificacaoVigencia` não é confiável (há aditivos com
# FALSE que prorrogam o prazo), então vale a maior dataVigenciaFim dos termos que
# não são rescisão. Na rescisão, dataVigenciaFim repete a vigência anterior; o
# encerramento é a dataAssinatura do termo de rescisão.
max_data <- function(x) {
  x <- as.Date(x)
  if (all(is.na(x))) as.Date(NA) else max(x, na.rm = TRUE)
}
min_data <- function(x) {
  x <- as.Date(x)
  if (all(is.na(x))) as.Date(NA) else min(x, na.rm = TRUE)
}

resumo_termos <- termos |>
  mutate(rescisao = grepl("Rescis", tipoTermoContratoNome)) |>
  group_by(chave_contrato) |>
  summarise(
    n_termos = n(),
    dataVigenciaFim_termos = max_data(dataVigenciaFim[!rescisao]),
    data_rescisao = min_data(dataAssinatura[rescisao]),
    .groups = "drop"
  )

# Contratos --------------------------------------------------------------------

contratos_brutos <- le_texto(file.path(DIR_COLETA, "contratos", "dados.csv"))
names(contratos_brutos) <- sub("^data\\.", "", names(contratos_brutos))

contratos <- contratos_brutos |>
  arrange(numeroControlePNCP, desc(dataAtualizacaoGlobal)) |>
  distinct(numeroControlePNCP, .keep_all = TRUE) |>
  mutate(
    chave_contrato = paste(orgaoEntidade.cnpj, anoContrato, sequencialContrato, sep = "-"),
    link_pncp = sprintf(
      "https://pncp.gov.br/app/contratos/%s/%s/%s",
      orgaoEntidade.cnpj, anoContrato, sequencialContrato
    )
  ) |>
  left_join(resumo_termos, by = "chave_contrato") |>
  mutate(
    n_termos = coalesce(n_termos, 0L),
    dataVigenciaFim_original = as.Date(dataVigenciaFim),
    prorrogado_por_termo = !is.na(dataVigenciaFim_termos) &
      (is.na(dataVigenciaFim_original) | dataVigenciaFim_termos > dataVigenciaFim_original),
    rescindido = !is.na(data_rescisao),
    dataVigenciaFim_efetiva = pmax(dataVigenciaFim_original, dataVigenciaFim_termos, na.rm = TRUE),
    dataVigenciaFim_efetiva = if_else(
      rescindido, pmin(dataVigenciaFim_efetiva, data_rescisao, na.rm = TRUE), dataVigenciaFim_efetiva
    ),
    dias_ate_vencimento = as.integer(dataVigenciaFim_efetiva - DATA_REFERENCIA),
    vigente = as.Date(dataVigenciaInicio) <= DATA_REFERENCIA &
      dataVigenciaFim_efetiva >= DATA_REFERENCIA,
    vence_em_ate_6_meses = vigente & dataVigenciaFim_efetiva <= seq(DATA_REFERENCIA, by = "6 months", length.out = 2)[2],
    vence_em_6_a_12_meses = vigente &
      dataVigenciaFim_efetiva > seq(DATA_REFERENCIA, by = "6 months", length.out = 2)[2] &
      dataVigenciaFim_efetiva <= seq(DATA_REFERENCIA, by = "12 months", length.out = 2)[2],
    compra_no_catalogo = numeroControlePncpCompra %in% contratacoes$data.numeroControlePNCP,
    data_referencia = DATA_REFERENCIA
  ) |>
  select(
    numeroControlePNCP, link_pncp,
    cnpj_orgao = orgaoEntidade.cnpj, orgao = orgaoEntidade.razaoSocial,
    unidade = unidadeOrgao.nomeUnidade,
    anoContrato, sequencialContrato, numeroContratoEmpenho, processo,
    tipoContrato = tipoContrato.nome, categoriaProcesso = categoriaProcesso.nome,
    objetoContrato, informacaoComplementar,
    tipoPessoa, niFornecedor, nomeRazaoSocialFornecedor,
    valorInicial, valorGlobal, valorParcela, numeroParcelas, valorAcumulado,
    dataAssinatura, dataVigenciaInicio, dataVigenciaFim_original,
    n_termos, dataVigenciaFim_termos, prorrogado_por_termo, rescindido, data_rescisao,
    dataVigenciaFim_efetiva,
    data_referencia, dias_ate_vencimento, vigente,
    vence_em_ate_6_meses, vence_em_6_a_12_meses,
    numeroControlePncpCompra, compra_no_catalogo, numeroControlePncpAta,
    receita, numeroRetificacao, dataPublicacaoPncp, dataAtualizacaoGlobal,
    usuarioNome
  ) |>
  arrange(cnpj_orgao, as.integer(anoContrato), as.integer(sequencialContrato))

orgaos_fora <- setdiff(contratos$cnpj_orgao, c("28576080000147", "31849524000185", "01606604000149"))
if (length(orgaos_fora) > 0) warning("Contratos de CNPJs fora da lista: ", paste(orgaos_fora, collapse = ", "))

# Resultados -------------------------------------------------------------------

resultados_brutos <- le_texto(file.path(DIR_COLETA, "resultados", "dados.csv"))

itens_chave <- itens |>
  select(
    numeroControlePNCP, numeroItem, endpoint_itens = endpoint, orgao, modalidade,
    descricao, medicamento, materialOuServicoNome, unidadeMedida,
    quantidade_estimada = quantidade, valorUnitarioEstimado, valorTotal_estimado = valorTotal,
    tipoBeneficioNome, criterioJulgamentoNome
  )

resultados <- resultados_brutos |>
  mutate(
    endpoint_itens = sub("/[0-9]+/resultados$", "", endpoint),
    numeroItem = sub("^.*/itens/([0-9]+)/resultados$", "\\1", endpoint)
  ) |>
  inner_join(itens_chave, by = c("endpoint_itens", "numeroItem")) |>
  mutate(cancelado = !is.na(dataCancelamento) | situacaoCompraItemResultadoId %in% "2") |>
  select(
    numeroControlePNCP, numeroItem, orgao, modalidade, descricao, medicamento,
    materialOuServicoNome, unidadeMedida, quantidade_estimada, valorUnitarioEstimado,
    valorTotal_estimado, tipoBeneficioNome, criterioJulgamentoNome,
    sequencialResultado, situacaoCompraItemResultadoNome, cancelado,
    niFornecedor, nomeRazaoSocialFornecedor, tipoPessoa, porteFornecedorNome,
    naturezaJuridicaNome, quantidadeHomologada, valorUnitarioHomologado,
    valorTotalHomologado, percentualDesconto, aplicacaoBeneficioMeEpp,
    dataResultado, dataCancelamento, motivoCancelamento,
    localidadeFornecedor.uf, localidadeFornecedor.nomeMunicipio, endpoint
  ) |>
  arrange(numeroControlePNCP, as.integer(numeroItem), as.integer(sequencialResultado))

sem_chave <- setdiff(
  sub("/[0-9]+/resultados$", "", resultados_brutos$endpoint), itens_chave$endpoint_itens
)
if (length(sem_chave) > 0) warning(length(sem_chave), " endpoints de resultados sem item correspondente.")

fornecedores <- resultados |>
  filter(!cancelado) |>
  group_by(niFornecedor) |>
  summarise(
    nomeRazaoSocialFornecedor = first(nomeRazaoSocialFornecedor),
    tipoPessoa = first(tipoPessoa),
    porteFornecedorNome = first(porteFornecedorNome),
    n_compras = n_distinct(numeroControlePNCP),
    n_itens = n_distinct(paste(numeroControlePNCP, numeroItem)),
    valor_total_homologado = sum(num(valorTotalHomologado), na.rm = TRUE),
    orgaos = paste(sort(unique(orgao)), collapse = "; "),
    .groups = "drop"
  ) |>
  arrange(desc(valor_total_homologado))

# Gravação ---------------------------------------------------------------------

write_csv(contratos, file.path(DIR_SAIDA, "contratos.csv"), na = "")
write_csv(termos, file.path(DIR_SAIDA, "termos-contratos.csv"), na = "")
write_csv(resultados, file.path(DIR_SAIDA, "itens-resultados.csv"), na = "")
write_csv(fornecedores, file.path(DIR_SAIDA, "resumo-fornecedores.csv"), na = "")

# Resumo -----------------------------------------------------------------------

cat(sprintf("\nData de referência: %s\n", DATA_REFERENCIA))
cat(sprintf("\nContratos: %d (linhas brutas: %d)\n", nrow(contratos), nrow(contratos_brutos)))
print(count(contratos, orgao))
print(count(contratos, anoContrato))
print(count(contratos, tipoContrato))
cat(sprintf(
  "Com compra no catálogo: %d | sem numeroControlePncpCompra: %d | compra fora do catálogo: %d\n",
  sum(contratos$compra_no_catalogo),
  sum(is.na(contratos$numeroControlePncpCompra)),
  sum(!contratos$compra_no_catalogo & !is.na(contratos$numeroControlePncpCompra))
))
cat(sprintf(
  "Termos: %d, em %d contratos; prorrogados por termo: %d; rescindidos: %d\n",
  nrow(termos), sum(contratos$n_termos > 0), sum(contratos$prorrogado_por_termo),
  sum(contratos$rescindido)
))
vigentes <- filter(contratos, vigente)
cat(sprintf(
  "Valor global dos vigentes: R$ %s (sem a maior concessão: R$ %s)\n",
  format(sum(num(vigentes$valorGlobal), na.rm = TRUE), big.mark = ".", decimal.mark = ",", nsmall = 2),
  format(sum(sort(num(vigentes$valorGlobal), decreasing = TRUE)[-1], na.rm = TRUE),
         big.mark = ".", decimal.mark = ",", nsmall = 2)
))
cat(sprintf(
  "Vigentes: %d | vencem em até 6 meses: %d | em 6 a 12 meses: %d\n",
  sum(contratos$vigente, na.rm = TRUE),
  sum(contratos$vence_em_ate_6_meses, na.rm = TRUE),
  sum(contratos$vence_em_6_a_12_meses, na.rm = TRUE)
))
cat(sprintf(
  "Valor global somado: R$ %s | fornecedores distintos: %d\n",
  format(sum(num(contratos$valorGlobal), na.rm = TRUE), big.mark = ".", decimal.mark = ",", nsmall = 2),
  n_distinct(contratos$niFornecedor)
))

cat(sprintf(
  "\nResultados: %d linhas, %d itens com resultado (de %d), %d compras, %d cancelados\n",
  nrow(resultados),
  n_distinct(paste(resultados$numeroControlePNCP, resultados$numeroItem)),
  nrow(itens),
  n_distinct(resultados$numeroControlePNCP),
  sum(resultados$cancelado)
))
cat(sprintf(
  "Itens com temResultado = TRUE sem resultado coletado: %d\n",
  nrow(anti_join(
    filter(itens, temResultado == "TRUE"),
    distinct(resultados, numeroControlePNCP, numeroItem),
    by = c("numeroControlePNCP", "numeroItem")
  ))
))
cat(sprintf("Fornecedores vencedores distintos: %d\n", nrow(fornecedores)))
print(count(fornecedores, porteFornecedorNome))
cat(sprintf(
  "Valor homologado somado (não cancelados): R$ %s\n",
  format(sum(fornecedores$valor_total_homologado), big.mark = ".", decimal.mark = ",", nsmall = 2)
))
