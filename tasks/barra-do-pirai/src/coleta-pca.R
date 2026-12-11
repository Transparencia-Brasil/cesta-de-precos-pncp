# Coleta no PNCP os Planos de Contratações Anuais (PCA) dos órgãos municipais de
# Barra do Piraí.
#
# Uso (a partir da raiz do projeto):
#   Rscript tasks/barra-do-pirai/src/coleta-pca.R
#
# Para cada CNPJ e ano (de ANO_INICIAL até o ano seguinte ao corrente), consulta
# /v1/orgaos/{cnpj}/pca/{ano}/quantidade e, se houver plano, baixa o CSV oficial
# do PCA (/v1/orgaos/{cnpj}/pca/{ano}/csv, separado por ";" e com vírgula
# decimal). Saídas em tasks/barra-do-pirai/outputs/coleta/pca/ (não versionadas):
#   - pca-<cnpj>-<ano>.csv: o CSV como veio da API;
#   - consultas.csv: CNPJ, ano e quantidade de planos de cada consulta.

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(here)
  library(httr2)
})

CNPJS_MUNICIPAIS <- c(
  "28576080000147" = "MUNICIPIO DE BARRA DO PIRAI",
  "31849524000185" = "CAMARA MUNICIPAL DE BARRA DO PIRAI",
  "01606604000149" = "FUNDO MUNICIPAL DE SAUDE DE BARRA DO PIRAI"
)
ANO_INICIAL <- 2023L
URL_BASE <- "https://pncp.gov.br/api/pncp/v1/orgaos"

DIR_PCA <- here("tasks", "barra-do-pirai", "outputs", "coleta", "pca")
dir.create(DIR_PCA, showWarnings = FALSE, recursive = TRUE)

requisita <- function(url) {
  request(url) |>
    req_throttle(capacity = 1, fill_time_s = 2, realm = "pncp.gov.br") |>
    req_timeout(120) |>
    req_retry(max_tries = 4) |>
    req_perform()
}

anos <- seq(ANO_INICIAL, as.integer(format(Sys.Date(), "%Y")) + 1L)
grade <- expand.grid(cnpj = names(CNPJS_MUNICIPAIS), ano = anos, stringsAsFactors = FALSE)

consultas <- grade |>
  rowwise() |>
  mutate(quantidade_planos = {
    resp <- requisita(sprintf("%s/%s/pca/%d/quantidade", URL_BASE, cnpj, ano))
    as.integer(resp_body_string(resp))
  }) |>
  ungroup()

write_csv(consultas, file.path(DIR_PCA, "consultas.csv"))

com_plano <- filter(consultas, quantidade_planos > 0)
for (i in seq_len(nrow(com_plano))) {
  cnpj <- com_plano$cnpj[[i]]
  ano <- com_plano$ano[[i]]
  destino <- file.path(DIR_PCA, sprintf("pca-%s-%d.csv", cnpj, ano))
  resp <- requisita(sprintf("%s/%s/pca/%d/csv", URL_BASE, cnpj, ano))
  writeBin(resp_body_raw(resp), destino)
  message(sprintf("PCA %s %d: %s", cnpj, ano, basename(destino)))
}

message(sprintf(
  "%d consultas, %d com PCA publicado.", nrow(consultas), nrow(com_plano)
))
print(as.data.frame(consultas))
