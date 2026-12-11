# Exporta para uma planilha Google as tabelas da task de Barra do Piraí, uma
# aba por tabela: Sobre, Contratações, Itens, Resultados, Contratos, Termos,
# Fornecedores e PCA.
#
# Uso (a partir da raiz do projeto):
#   DRIVE_AUTH_EMAIL=<email> Rscript tasks/barra-do-pirai/src/exporta-planilha.R <ID_DA_PLANILHA>
#
# Depende das saídas de extrai-barra-do-pirai.R, coleta-contratos.R,
# coleta-resultados.R (ETL), consolida-contratos-resultados.R e coleta-pca.R.
# Abas com os mesmos nomes são sobrescritas; as demais abas não são tocadas.
# A autenticação segue src/ETL/loaders/upload-datapackages.R: token OAuth do
# googledrive para DRIVE_AUTH_EMAIL, reaproveitado pelo googlesheets4.

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(here)
  library(googledrive)
  library(googlesheets4)
})

args <- commandArgs(trailingOnly = TRUE)
if (length(args) < 1) stop("Informe o ID da planilha Google de destino.", call. = FALSE)
ID_PLANILHA <- args[[1]]

DIR_SAIDA <- here("tasks", "barra-do-pirai", "outputs")
DIR_PCA <- file.path(DIR_SAIDA, "coleta", "pca")
DATA_COLETA <- "09/12/2026"

# Leitura e tipagem ------------------------------------------------------------

le_texto <- function(arquivo) {
  read_csv(file.path(DIR_SAIDA, arquivo), col_types = cols(.default = "c"), progress = FALSE)
}

#' Prepara uma tabela para a planilha
#'
#' Remove colunas vazias e técnicas; converte valores e contagens em número,
#' datas AAAA-MM-DD em Date, data-hora ISO em texto legível e TRUE/FALSE em
#' Sim/Não. Identificadores (CNPJ, números de controle, anos) ficam como texto.
prepara <- function(df, remover = character()) {
  df <- select(df, -any_of(remover))
  df <- df[, vapply(df, function(x) any(!is.na(x) & x != ""), logical(1)), drop = FALSE]

  numericas <- grepl(
    "^(valor|quantidade|percentual|n_|dias_|numeroItem$|numeroParcelas$|prazoAditadoDias$|sequencial)",
    names(df)
  )
  df[numericas] <- lapply(df[numericas], function(x) suppressWarnings(as.numeric(x)))

  for (col in names(df)[!numericas]) {
    x <- df[[col]]
    preenchidos <- x[!is.na(x) & x != ""]
    if (length(preenchidos) == 0) next
    if (all(grepl("^\\d{4}-\\d{2}-\\d{2}$", preenchidos))) {
      df[[col]] <- as.Date(x)
    } else if (all(grepl("^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}", preenchidos))) {
      df[[col]] <- sub("T", " ", x, fixed = TRUE)
    } else if (all(preenchidos %in% c("TRUE", "FALSE"))) {
      df[[col]] <- ifelse(is.na(x), NA_character_, ifelse(x == "TRUE", "Sim", "Não"))
    }
  }
  df
}

contratacoes <- le_texto("contratacoes.csv")
names(contratacoes) <- sub("^data\\.", "", names(contratacoes))
contratacoes <- prepara(contratacoes, c("pacote", "n_pacotes", "pacotes", "endpoint", "endpoint_itens"))

itens <- prepara(le_texto("itens.csv"), "endpoint")
resultados <- prepara(le_texto("itens-resultados.csv"), "endpoint")
contratos <- prepara(le_texto("contratos.csv")) |>
  relocate(numeroControlePNCP, numeroControlePncpCompra)
fornecedores <- prepara(le_texto("resumo-fornecedores.csv"))

# Termos: troca a chave interna (cnpj-ano-sequencial) pelo número de controle do contrato
chave_contratos <- le_texto("contratos.csv") |>
  transmute(
    chave_contrato = paste(cnpj_orgao, anoContrato, sequencialContrato, sep = "-"),
    numeroControlePNCP_contrato = numeroControlePNCP
  )
termos <- le_texto("termos-contratos.csv") |>
  left_join(chave_contratos, by = "chave_contrato") |>
  relocate(numeroControlePNCP_contrato, sequencialTermoContrato) |>
  prepara(c("endpoint", "chave_contrato"))
stopifnot(!anyNA(termos$numeroControlePNCP_contrato))

arquivos_pca <- list.files(DIR_PCA, pattern = "^pca-[0-9]+-[0-9]{4}\\.csv$", full.names = TRUE)
pca <- bind_rows(lapply(arquivos_pca, function(arq) {
  partes <- regmatches(basename(arq), regexec("^pca-([0-9]+)-([0-9]{4})\\.csv$", basename(arq)))[[1]]
  read_delim(
    arq, delim = ";", col_types = cols(.default = "c"),
    locale = locale(encoding = "UTF-8"), progress = FALSE
  ) |>
    mutate(`CNPJ do órgão` = partes[[2]], `Ano do PCA` = partes[[3]], .before = 1)
}))
colunas_valor_pca <- grep("^(Quantidade|Valor)", names(pca), value = TRUE)
pca <- pca |>
  mutate(
    across(all_of(colunas_valor_pca), \(x) parse_number(x, locale = locale(decimal_mark = ",", grouping_mark = "."))),
    `Data Desejada` = as.Date(`Data Desejada`, format = "%d/%m/%Y")
  )

# Aba "Sobre" ------------------------------------------------------------------

periodo_contratos <- range(as.integer(contratos$anoContrato))

abas <- tibble::tribble(
  ~Aba, ~Conteúdo, ~`Uma linha por`, ~Fonte,
  "Contratações", "Compras publicadas pelos órgãos municipais, com objeto, modalidade, valores e datas. Versão mais recente de cada compra. Cobre as compras atualizadas no PNCP de jan/2025 a 15/10/2026.", "compra (numeroControlePNCP)", "PNCP, API de consulta /v1/contratacoes/atualizacao (data-package da Cesta de Preços)",
  "Itens", "Itens das compras, com descrição, quantidade, valor estimado, benefício ME/EPP e a marcação de medicamento.", "item (numeroControlePNCP + numeroItem)", "PNCP, /v1/orgaos/{cnpj}/compras/{ano}/{sequencial}/itens (data-package)",
  "Resultados", "Resultados (vencedores) de todos os itens, com fornecedor, porte, quantidade e valor homologados.", "resultado de item", "PNCP, /v1/orgaos/{cnpj}/compras/{ano}/{sequencial}/itens/{numeroItem}/resultados, coletado em 09/12/2026",
  "Contratos", sprintf("Todos os contratos publicados pelos três órgãos (%d a %d), com fornecedor, objeto, valores, assinatura, vigência original e efetiva, termos, rescisão e marcas de vencimento.", periodo_contratos[1], periodo_contratos[2]), "contrato (numeroControlePNCP)", "PNCP, API de consulta /v1/contratos, coletado em 09/12/2026",
  "Termos", "Termos aditivos, de apostilamento e de rescisão dos contratos com vigência original terminando a partir de 2024.", "termo de contrato", "PNCP, /v1/orgaos/{cnpj}/contratos/{ano}/{sequencial}/termos, coletado em 09/12/2026",
  "Fornecedores", "Vencedores por CNPJ, sem os resultados cancelados: porte, número de compras e itens, valor homologado e órgãos.", "fornecedor (niFornecedor)", "Calculado a partir da aba Resultados",
  "PCA", "Itens do Plano de Contratações Anual publicado no PNCP. Só a Prefeitura publicou PCA, e só o de 2025.", "item do PCA", "PNCP, /v1/orgaos/{cnpj}/pca/{ano}/csv, coletado em 09/12/2026"
) |>
  mutate(Linhas = gs4_formula(sprintf("=COUNTA('%s'!A:A)-1", Aba)), .after = `Uma linha por`)

relacoes <- tibble::tribble(
  ~Aba, ~Coluna, ~`Aponta para`,
  "Itens", "numeroControlePNCP", "Contratações: numeroControlePNCP",
  "Resultados", "numeroControlePNCP + numeroItem", "Itens: numeroControlePNCP + numeroItem",
  "Resultados", "niFornecedor", "Fornecedores: niFornecedor",
  "Contratos", "numeroControlePncpCompra", "Contratações: numeroControlePNCP (compra que originou o contrato; compra_no_catalogo = Não quando ela é anterior a jan/2025 ou não está na aba)",
  "Contratos", "niFornecedor", "Fornecedores: niFornecedor (só quando o contratado também venceu um item da aba Resultados)",
  "Termos", "numeroControlePNCP_contrato", "Contratos: numeroControlePNCP",
  "PCA", "Identificador da Futura Contratação", "Sem ligação direta com as compras no PNCP"
)

notas <- c(
  "Barra do Piraí (RJ): dados públicos de compras do PNCP",
  sprintf("Órgãos: Prefeitura (CNPJ 28576080000147), Câmara Municipal (31849524000185) e Fundo Municipal de Saúde (01606604000149). Dados coletados pela Transparência Brasil; coleta concluída em %s.", DATA_COLETA),
  "Vigência efetiva dos contratos: maior data de fim entre o contrato e os termos aditivos. Em contrato rescindido, vale a data de assinatura da rescisão. As marcas de vencimento usam 09/12/2026 como data de referência.",
  "Somas de valores contam duas vezes as compras republicadas (por exemplo, 156/2025 e 160/2025). O contrato 28576080000147-2-000007/2026, uma concessão de 20 anos, sozinho soma R$ 775,7 milhões.",
  "Datas e valores estão como datas e números; CNPJs, números de controle e anos estão como texto."
)

# Gravação ---------------------------------------------------------------------

email <- Sys.getenv("DRIVE_AUTH_EMAIL")
if (!nzchar(email)) stop("Defina DRIVE_AUTH_EMAIL com o e-mail da conta Google.", call. = FALSE)
drive_auth(email = email)
gs4_auth(token = drive_token())

planilha <- as_sheets_id(ID_PLANILHA)

tabelas <- list(
  "Contratações" = contratacoes,
  "Itens" = itens,
  "Resultados" = resultados,
  "Contratos" = contratos,
  "Termos" = termos,
  "Fornecedores" = fornecedores,
  "PCA" = pca
)

for (nome in names(tabelas)) {
  message(sprintf("Gravando %s: %d linhas x %d colunas", nome, nrow(tabelas[[nome]]), ncol(tabelas[[nome]])))
  sheet_write(tabelas[[nome]], ss = planilha, sheet = nome)
}

message("Gravando Sobre")
sheet_write(tibble(x = character()), ss = planilha, sheet = "Sobre")
range_write(planilha, tibble(x = notas), sheet = "Sobre", range = "A1", col_names = FALSE)
linha_abas <- length(notas) + 2
range_write(planilha, abas, sheet = "Sobre", range = sprintf("A%d", linha_abas))
linha_relacoes <- linha_abas + nrow(abas) + 2
range_write(planilha, tibble(x = "Como as abas se ligam"), sheet = "Sobre",
            range = sprintf("A%d", linha_relacoes), col_names = FALSE)
range_write(planilha, relacoes, sheet = "Sobre", range = sprintf("A%d", linha_relacoes + 1))
sheet_relocate(planilha, sheet = "Sobre", .before = 1)

message("Exportação concluída: ", drive_link(planilha))
