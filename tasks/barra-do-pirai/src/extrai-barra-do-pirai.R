# Extrai do data-package as contratações e os itens dos órgãos municipais de
# Barra do Piraí (RJ, IBGE 3300308), sem acessar a API do PNCP nem o banco.
#
# Uso (a partir da raiz do projeto):
#   Rscript tasks/barra-do-pirai/src/extrai-barra-do-pirai.R
#
# Saídas em tasks/barra-do-pirai/outputs/ (não versionadas).

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
})

CODIGO_IBGE <- "3300308"
CNPJS_MUNICIPAIS <- c(
  "28576080000147" = "MUNICIPIO DE BARRA DO PIRAI",
  "31849524000185" = "CAMARA MUNICIPAL DE BARRA DO PIRAI",
  "01606604000149" = "FUNDO MUNICIPAL DE SAUDE DE BARRA DO PIRAI"
)
TAMANHO_CHUNK <- 50000

DIR_PACOTES <- here::here("coleta", "data-package")
DIR_SAIDA <- here::here("tasks", "barra-do-pirai", "outputs")
dir.create(DIR_SAIDA, showWarnings = FALSE, recursive = TRUE)

# Pacotes ----------------------------------------------------------------------

#' Lista os diretórios DATA do data-package em ordem cronológica
#'
#' Cobre os nomes fora do padrão (DIAS-16-A-25, DIA-01-ATE-05) usando o
#' primeiro dia do período como critério de ordenação.
lista_pacotes <- function(dir_pacotes) {
  arquivos <- list.files(
    dir_pacotes, pattern = "^contratacoes\\.csv$",
    recursive = TRUE, full.names = TRUE
  )
  dirs <- dirname(arquivos)
  rotulos <- sub("/DATA$", "", substring(dirs, nchar(dir_pacotes) + 2))
  partes <- strsplit(rotulos, "/", fixed = TRUE)

  ano <- as.integer(vapply(partes, `[`, "", 1))
  mes <- as.integer(sub(" .*$", "", vapply(partes, `[`, "", 2)))
  periodo <- vapply(partes, `[`, "", 3)
  dia <- vapply(periodo, function(p) {
    n <- as.integer(regmatches(p, regexpr("[0-9]+", p)))
    if (grepl("^QUINZENA-", p)) (n - 1L) * 15L + 1L else n
  }, integer(1), USE.NAMES = FALSE)

  tibble(pacote = rotulos, dir = dirs, ano, mes, dia) |>
    arrange(ano, mes, dia) |>
    mutate(ordem_pacote = row_number())
}

#' Lê um CSV em chunks como texto, mantendo só as linhas que passam no filtro
le_filtrado <- function(caminho, filtro, col_types = cols(.default = "c")) {
  if (!file.exists(caminho)) {
    return(tibble())
  }
  read_csv_chunked(
    caminho,
    DataFrameCallback$new(function(x, pos) filtro(x)),
    chunk_size = TAMANHO_CHUNK,
    col_types = col_types,
    progress = FALSE
  )
}

pacotes <- lista_pacotes(DIR_PACOTES)
message(sprintf("%d pacotes encontrados em %s.", nrow(pacotes), DIR_PACOTES))

# Contratações -----------------------------------------------------------------

filtra_contratacoes <- function(x) {
  esfera <- if ("data.orgaoEntidade.esferaId" %in% names(x)) {
    x[["data.orgaoEntidade.esferaId"]]
  } else {
    NA_character_
  }
  manter <- x[["data.orgaoEntidade.cnpj"]] %in% names(CNPJS_MUNICIPAIS) |
    (x[["data.unidadeOrgao.codigoIbge"]] %in% CODIGO_IBGE &
       esfera %in% "M")
  x[manter, , drop = FALSE]
}

contratacoes_brutas <- bind_rows(lapply(seq_len(nrow(pacotes)), function(i) {
  p <- pacotes[i, ]
  message(sprintf("[contratações] %s", p$pacote))
  le_filtrado(file.path(p$dir, "contratacoes.csv"), filtra_contratacoes) |>
    mutate(pacote = p$pacote, ordem_pacote = p$ordem_pacote)
}))

cnpjs_novos <- setdiff(
  unique(contratacoes_brutas[["data.orgaoEntidade.cnpj"]]),
  names(CNPJS_MUNICIPAIS)
)
if (length(cnpjs_novos) > 0) {
  warning(sprintf(
    "Órgãos municipais com IBGE %s fora da lista de CNPJs: %s.",
    CODIGO_IBGE, paste(cnpjs_novos, collapse = ", ")
  ), call. = FALSE)
}

rastreio_pacotes <- contratacoes_brutas |>
  group_by(data.numeroControlePNCP) |>
  summarise(
    n_pacotes = n_distinct(pacote),
    pacotes = paste(unique(pacote), collapse = " | "),
    .groups = "drop"
  )

contratacoes <- contratacoes_brutas |>
  mutate(
    .atualizacao = coalesce(
      .data[["data.dataAtualizacaoGlobal"]], .data[["data.dataAtualizacao"]]
    )
  ) |>
  arrange(data.numeroControlePNCP, desc(.atualizacao), desc(ordem_pacote)) |>
  distinct(data.numeroControlePNCP, .keep_all = TRUE) |>
  select(-.atualizacao) |>
  left_join(rastreio_pacotes, by = "data.numeroControlePNCP") |>
  mutate(
    endpoint_itens = sprintf(
      "https://pncp.gov.br/api/pncp/v1/orgaos/%s/compras/%s/%s/itens",
      data.orgaoEntidade.cnpj, data.anoCompra, data.sequencialCompra
    ),
    link_pncp = sprintf(
      "https://pncp.gov.br/app/editais/%s/%s/%s",
      data.orgaoEntidade.cnpj, data.anoCompra, data.sequencialCompra
    )
  )

colunas_principais <- c(
  "data.numeroControlePNCP", "data.orgaoEntidade.cnpj",
  "data.orgaoEntidade.razaoSocial", "data.unidadeOrgao.nomeUnidade",
  "data.unidadeOrgao.codigoIbge", "data.unidadeOrgao.municipioNome",
  "data.anoCompra", "data.sequencialCompra", "data.numeroCompra",
  "data.processo", "data.modalidadeNome", "data.modoDisputaNome",
  "data.amparoLegal.nome", "data.situacaoCompraNome", "data.srp",
  "data.objetoCompra", "data.informacaoComplementar",
  "data.valorTotalEstimado", "data.valorTotalHomologado",
  "data.dataPublicacaoPncp", "data.dataAberturaProposta",
  "data.dataEncerramentoProposta", "data.dataAtualizacaoGlobal",
  "data.linkSistemaOrigem", "data.usuarioNome", "link_pncp",
  "endpoint_itens", "pacote", "n_pacotes", "pacotes"
)
contratacoes <- contratacoes |>
  select(any_of(colunas_principais), everything()) |>
  select(-any_of(c("ordem_pacote", "empty", "numeroPagina",
                   "paginasRestantes", "totalPaginas", "totalRegistros")))

# Itens ------------------------------------------------------------------------

endpoints_alvo <- unique(contratacoes$endpoint_itens)

filtra_endpoints <- function(x) x[x$endpoint %in% endpoints_alvo, , drop = FALSE]

itens_brutos <- bind_rows(lapply(seq_len(nrow(pacotes)), function(i) {
  p <- pacotes[i, ]
  message(sprintf("[itens] %s", p$pacote))
  le_filtrado(file.path(p$dir, "itens.csv"), filtra_endpoints) |>
    mutate(pacote_item = p$pacote, ordem_pacote = p$ordem_pacote)
}))

tipos_medicamentos <- cols_only(
  endpoint = "c", numeroItem = "c", codigo_pdm = "c", codigo_br = "c",
  similaridade = "c", medicamento = "c"
)
medicamentos <- bind_rows(lapply(seq_len(nrow(pacotes)), function(i) {
  p <- pacotes[i, ]
  message(sprintf("[medicamentos] %s", p$pacote))
  suppressWarnings(le_filtrado(
    file.path(p$dir, "itens-medicamentos.csv"), filtra_endpoints,
    col_types = tipos_medicamentos
  )) |>
    mutate(ordem_pacote = p$ordem_pacote)
})) |>
  arrange(endpoint, numeroItem, desc(ordem_pacote)) |>
  distinct(endpoint, numeroItem, .keep_all = TRUE) |>
  select(-ordem_pacote)

itens <- itens_brutos |>
  arrange(endpoint, numeroItem, desc(ordem_pacote)) |>
  distinct(endpoint, numeroItem, .keep_all = TRUE) |>
  select(-ordem_pacote) |>
  left_join(
    contratacoes |>
      select(
        endpoint = endpoint_itens, numeroControlePNCP = data.numeroControlePNCP,
        orgao = data.orgaoEntidade.razaoSocial, modalidade = data.modalidadeNome,
        objetoCompra = data.objetoCompra
      ),
    by = "endpoint"
  ) |>
  left_join(
    medicamentos |> rename(classificado_medicamento = medicamento),
    by = c("endpoint", "numeroItem")
  ) |>
  mutate(
    medicamento = coalesce(toupper(classificado_medicamento) == "TRUE", FALSE)
  ) |>
  select(numeroControlePNCP, numeroItem, orgao, modalidade, descricao,
         medicamento, everything(), -classificado_medicamento) |>
  arrange(numeroControlePNCP, as.integer(numeroItem))

# Resultados (só medicamentos) -------------------------------------------------

compras_alvo <- unique(contratacoes$data.numeroControlePNCP)
filtra_compras <- function(x) {
  x[x$numeroControlePNCPCompra %in% compras_alvo, , drop = FALSE]
}

resultados <- bind_rows(lapply(seq_len(nrow(pacotes)), function(i) {
  p <- pacotes[i, ]
  arquivos <- file.path(p$dir, c(
    "itens-medicamentos-resultados.csv",
    "itens-medicamentos-resultados-recoleta.csv"
  ))
  bind_rows(lapply(arquivos, function(arq) {
    le_filtrado(arq, filtra_compras) |>
      mutate(arquivo_origem = basename(arq))
  })) |>
    mutate(pacote_resultado = p$pacote, ordem_pacote = p$ordem_pacote)
}))
if (nrow(resultados) > 0) {
  resultados <- resultados |>
    arrange(numeroControlePNCPCompra, numeroItem, sequencialResultado,
            desc(ordem_pacote)) |>
    distinct(numeroControlePNCPCompra, numeroItem, sequencialResultado,
             .keep_all = TRUE) |>
    select(-ordem_pacote)
}

# Resumo -----------------------------------------------------------------------

num <- function(x) suppressWarnings(as.numeric(x))

resumo_por_pacote <- contratacoes_brutas |>
  count(pacote, ordem_pacote, data.orgaoEntidade.razaoSocial,
        name = "linhas_contratacoes") |>
  arrange(ordem_pacote) |>
  select(-ordem_pacote)

# Gravação ---------------------------------------------------------------------

write_csv(contratacoes, file.path(DIR_SAIDA, "contratacoes.csv"), na = "")
write_csv(itens, file.path(DIR_SAIDA, "itens.csv"), na = "")
write_csv(resultados, file.path(DIR_SAIDA, "itens-medicamentos-resultados.csv"),
          na = "")
write_csv(resumo_por_pacote, file.path(DIR_SAIDA, "resumo-por-pacote.csv"),
          na = "")

# Console ----------------------------------------------------------------------

cat("\n== Contratações (compras distintas) ==\n")
cat(sprintf("Linhas brutas: %d | distintas: %d\n",
            nrow(contratacoes_brutas), nrow(contratacoes)))
print(count(contratacoes, data.orgaoEntidade.razaoSocial, sort = TRUE))
print(count(contratacoes, data.anoCompra))
print(count(contratacoes, data.modalidadeNome, sort = TRUE), n = Inf)
print(count(contratacoes, data.situacaoCompraNome, sort = TRUE))
cat(sprintf("Valor total estimado: R$ %s | homologado: R$ %s\n",
            format(sum(num(contratacoes$data.valorTotalEstimado), na.rm = TRUE),
                   big.mark = ".", decimal.mark = ",", nsmall = 2),
            format(sum(num(contratacoes$data.valorTotalHomologado),
                       na.rm = TRUE),
                   big.mark = ".", decimal.mark = ",", nsmall = 2)))

cat("\n== Itens ==\n")
compras_sem_itens <- setdiff(endpoints_alvo, itens$endpoint)
cat(sprintf("Itens distintos: %d | de medicamentos: %d\n",
            nrow(itens), sum(itens$medicamento)))
cat(sprintf("Compras sem itens no data-package: %d de %d\n",
            length(compras_sem_itens), length(endpoints_alvo)))
print(count(itens, materialOuServicoNome, sort = TRUE))
print(count(itens, tipoBeneficioNome, sort = TRUE))
print(count(itens, criterioJulgamentoNome, sort = TRUE))

cat("\n== Resultados de medicamentos ==\n")
cat(sprintf("Linhas: %d | fornecedores distintos: %d\n",
            nrow(resultados),
            if (nrow(resultados) > 0) n_distinct(resultados$niFornecedor) else 0))

stopifnot(
  !anyDuplicated(contratacoes$data.numeroControlePNCP),
  !anyDuplicated(itens[c("endpoint", "numeroItem")])
)
cat(sprintf("\nArquivos gravados em %s\n", DIR_SAIDA))
