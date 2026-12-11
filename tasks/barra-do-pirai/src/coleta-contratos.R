# Coleta na API do PNCP os contratos dos órgãos municipais de Barra do Piraí
# e os termos aditivos dos contratos recentes.
#
# Uso (a partir da raiz do projeto):
#   Rscript tasks/barra-do-pirai/src/coleta-contratos.R
#
# Etapas:
#   1. Contratos: /api/consulta/v1/contratos por CNPJ e por período de
#      publicação, de 2021 até hoje. A consulta é lenta (~20 s por mês, ~50 s por
#      ano) e o gateway devolve 504 perto de 60 s, então os anos com mais
#      contratos (a partir de ANO_JANELA_MENSAL) são consultados mês a mês.
#   2. Termos: /api/pncp/v1/orgaos/{cnpj}/contratos/{ano}/{seq}/termos para os
#      contratos com vigência original terminando a partir de DATA_CORTE_TERMOS.
#
# Saídas em tasks/barra-do-pirai/outputs/coleta/{contratos,termos}/ (não
# versionadas): dados.csv, erros.csv. Reexecutar retoma de onde parou: os
# endpoints que já estão em dados.csv (ou que retornaram 204) não são consultados
# de novo; os que falharam são tentados outra vez.

suppressPackageStartupMessages({
  library(dplyr)
  library(readr)
  library(here)
})

source(here("src/ETL/coletores/utils.R"))

CNPJS_MUNICIPAIS <- c(
  "28576080000147" = "MUNICIPIO DE BARRA DO PIRAI",
  "31849524000185" = "CAMARA MUNICIPAL DE BARRA DO PIRAI",
  "01606604000149" = "FUNDO MUNICIPAL DE SAUDE DE BARRA DO PIRAI"
)
ANO_INICIAL <- 2021L
ANO_JANELA_MENSAL <- 2025L
DATA_CORTE_TERMOS <- as.Date("2024-01-01")
TAMANHO_PAGINA <- 500L
TIMEOUT_SEGUNDOS <- 300
TENTATIVAS <- 3

DIR_COLETA <- here("tasks", "barra-do-pirai", "outputs", "coleta")

# Laço de coleta ---------------------------------------------------------------

#' Coleta uma lista de endpoints e grava dados.csv, sem_registros.csv e
#' erros.csv em `dir_saida`
#'
#' Ao contrário de `coleta()` (src/ETL/coletores/utils.R), não depende de
#' template: as respostas são lidas como texto e unidas com `bind_rows`, então
#' colunas que só aparecem em algumas respostas não desalinham o CSV.
coleta_lista <- function(endpoints, dir_saida) {
  dir.create(dir_saida, showWarnings = FALSE, recursive = TRUE)
  path_dados <- file.path(dir_saida, "dados.csv")
  path_vazios <- file.path(dir_saida, "sem_registros.csv")
  path_erros <- file.path(dir_saida, "erros.csv")

  le_texto <- function(path) {
    if (!file.exists(path)) return(tibble(endpoint = character()))
    x <- read_csv(path, col_types = cols(.default = "c"), progress = FALSE)
    if (!"endpoint" %in% names(x)) x$endpoint <- character(nrow(x))
    x
  }

  dados <- le_texto(path_dados)
  vazios <- le_texto(path_vazios)
  feitos <- unique(c(dados$endpoint, vazios$endpoint))
  pendentes <- setdiff(unique(endpoints), feitos)
  message(sprintf(
    "%s: %d endpoints, %d já coletados, %d pendentes.",
    basename(dir_saida), length(unique(endpoints)), length(feitos), length(pendentes)
  ))

  novos <- list()
  novos_vazios <- character()
  erros <- tibble(endpoint = character(), mensagem_erro = character())

  for (i in seq_along(pendentes)) {
    endpoint <- pendentes[[i]]
    resposta <- tryCatch(
      coleta_endpoint(
        endpoint,
        timeout_segundos = TIMEOUT_SEGUNDOS,
        tentativas_timeout = TENTATIVAS
      ),
      error = function(e) e
    )

    if (inherits(resposta, "error")) {
      erros <- add_row(erros, endpoint = endpoint, mensagem_erro = conditionMessage(resposta))
      message(sprintf("[%d/%d] erro: %s", i, length(pendentes), conditionMessage(resposta)))
    } else if (nrow(resposta) == 0) {
      novos_vazios <- c(novos_vazios, endpoint)
      message(sprintf("[%d/%d] sem registros", i, length(pendentes)))
    } else {
      novos[[length(novos) + 1]] <- mutate(resposta, across(everything(), as.character))
      message(sprintf("[%d/%d] %d linhas", i, length(pendentes), nrow(resposta)))
    }
  }

  dados <- bind_rows(dados, novos)
  vazios <- bind_rows(vazios, tibble(endpoint = novos_vazios))
  write_csv(dados, path_dados, na = "")
  write_csv(vazios, path_vazios, na = "")
  write_csv(erros, path_erros, na = "")

  message(sprintf(
    "%s: %d linhas em dados.csv, %d endpoints sem registros, %d erros nesta execução.",
    basename(dir_saida), nrow(dados), nrow(vazios), nrow(erros)
  ))
  invisible(dados)
}

# 1. Contratos -----------------------------------------------------------------

monta_endpoint_contratos <- function(cnpj, data_inicial, data_final, pagina) {
  paste0(
    "https://pncp.gov.br/api/consulta/v1/contratos?",
    "dataInicial=", format(data_inicial, "%Y%m%d"),
    "&dataFinal=", format(data_final, "%Y%m%d"),
    "&cnpjOrgao=", cnpj,
    "&pagina=", pagina,
    "&tamanhoPagina=", TAMANHO_PAGINA
  )
}

# Janelas anuais até ANO_JANELA_MENSAL - 1 e mensais a partir dele
inicio_anual <- seq(as.Date(sprintf("%d-01-01", ANO_INICIAL)),
                    as.Date(sprintf("%d-01-01", ANO_JANELA_MENSAL - 1L)), by = "year")
inicio_mensal <- seq(as.Date(sprintf("%d-01-01", ANO_JANELA_MENSAL)), Sys.Date(), by = "month")
janelas <- bind_rows(
  tibble(inicio = inicio_anual, fim = seq(inicio_anual[1], by = "year", length.out = length(inicio_anual) + 1)[-1] - 1),
  tibble(inicio = inicio_mensal, fim = seq(inicio_mensal[1], by = "month", length.out = length(inicio_mensal) + 1)[-1] - 1)
) |>
  mutate(fim = pmin(fim, Sys.Date()))
grade <- tidyr::crossing(cnpj = names(CNPJS_MUNICIPAIS), janelas)
endpoints_p1 <- mapply(monta_endpoint_contratos, grade$cnpj, grade$inicio, grade$fim, 1L, USE.NAMES = FALSE)

dir_contratos <- file.path(DIR_COLETA, "contratos")
contratos <- coleta_lista(endpoints_p1, dir_contratos)

# Páginas adicionais, se alguma consulta tiver mais de TAMANHO_PAGINA contratos
if (nrow(contratos) > 0 && any(as.integer(contratos$totalPaginas) > 1, na.rm = TRUE)) {
  multipagina <- contratos |>
    filter(as.integer(totalPaginas) > 1, grepl("&pagina=1&", endpoint, fixed = TRUE)) |>
    distinct(endpoint, totalPaginas)
  extras <- unlist(lapply(seq_len(nrow(multipagina)), function(i) {
    vapply(
      seq(2L, as.integer(multipagina$totalPaginas[[i]])),
      function(p) sub("&pagina=1&", paste0("&pagina=", p, "&"), multipagina$endpoint[[i]], fixed = TRUE),
      character(1)
    )
  }))
  contratos <- coleta_lista(c(endpoints_p1, extras), dir_contratos)
}

if (nrow(contratos) == 0) {
  stop("Nenhum contrato coletado; termos não serão consultados.", call. = FALSE)
}

# 2. Termos --------------------------------------------------------------------

alvos_termos <- contratos |>
  filter(as.Date(data.dataVigenciaFim) >= DATA_CORTE_TERMOS) |>
  distinct(data.orgaoEntidade.cnpj, data.anoContrato, data.sequencialContrato)

endpoints_termos <- sprintf(
  "https://pncp.gov.br/api/pncp/v1/orgaos/%s/contratos/%s/%s/termos",
  alvos_termos$data.orgaoEntidade.cnpj,
  alvos_termos$data.anoContrato,
  alvos_termos$data.sequencialContrato
)

coleta_lista(endpoints_termos, file.path(DIR_COLETA, "termos"))

message("Coleta de contratos e termos concluída.")
