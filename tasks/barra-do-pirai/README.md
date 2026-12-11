# Barra do Piraí: contratações, itens e critérios RDC 7 e RDC 8

Esta task reúne os dados dos órgãos municipais de Barra do Piraí (RJ, IBGE 3300308):

- extrai do `coleta/data-package/` as contratações e os itens;
- coleta na API do PNCP os contratos, os termos aditivos e os resultados de todos os itens.

Ela também avalia quais critérios da planilha "Barra do Piraí | Correspondência RDC 7 e RDC 8 x dados mínimos" (WWC Mini Sprint 2026-27) esses dados conseguem atender.

A task não acessa o banco.

## Como rodar

A partir da raiz do projeto, nesta ordem:

```bash
# 1. Contratações e itens do data-package (local, alguns minutos)
Rscript tasks/barra-do-pirai/src/extrai-barra-do-pirai.R

# 2. Resultados de todos os itens (API do PNCP, ~40 min)
Rscript src/ETL/coletores/coleta-resultados.R tasks/barra-do-pirai/outputs/itens.csv tasks/barra-do-pirai/outputs/coleta/resultados

# 3. Contratos e termos aditivos (API do PNCP, ~30 min)
Rscript tasks/barra-do-pirai/src/coleta-contratos.R

# 4. Consolidação (local); o argumento é a data de referência dos vencimentos
Rscript tasks/barra-do-pirai/src/consolida-contratos-resultados.R 2026-12-09

# 5. PCA dos três órgãos (API do PNCP, ~1 min)
Rscript tasks/barra-do-pirai/src/coleta-pca.R

# 6. Exportação para a planilha Google que serve de base de dados do município
DRIVE_AUTH_EMAIL=<email> Rscript tasks/barra-do-pirai/src/exporta-planilha.R <ID_DA_PLANILHA>
```

A etapa 6 grava uma aba por tabela: Sobre, Contratações, Itens, Resultados, Contratos, Termos, Fornecedores e PCA.
- A aba Sobre descreve cada aba e as colunas que ligam as abas entre si.
- Abas com os mesmos nomes são sobrescritas; as outras abas da planilha não são alteradas.
- A autenticação segue `src/ETL/loaders/upload-datapackages.R`.

Sobre cada etapa:

- **Etapa 1:** lê cerca de 9,7 GB de CSVs em chunks.
- **Etapa 2:** usa o coletor de resultados do ETL sem alterações. Ele recebe o `outputs/itens.csv`, que já tem as colunas `endpoint` e `numeroItem`.
- **Etapa 3:** consulta `/api/consulta/v1/contratos` por CNPJ, com janelas anuais de 2021 a 2024 e mensais a partir de 2025.
  - A consulta é lenta: cerca de 20 s por mês e 50 s por ano. O gateway do PNCP devolve 504 perto de 60 s, por isso os anos com mais contratos vão mês a mês.
  - Depois busca `/api/pncp/v1/orgaos/{cnpj}/contratos/{ano}/{seq}/termos` dos contratos com vigência original terminando a partir de 2024.
- **Etapas 2 e 3:** se forem interrompidas, retomam de onde pararam ao rodar de novo.

As coletas brutas ficam em `outputs/coleta/`. As saídas ficam em `outputs/`, que não é versionado:

| Arquivo | Conteúdo |
|---|---|
| `contratacoes.csv` | Uma linha por compra (`data.numeroControlePNCP`), com `link_pncp`, `endpoint_itens`, o pacote de origem e `pacotes`, a lista de todos os pacotes em que a compra apareceu. |
| `itens.csv` | Uma linha por item (`endpoint` + `numeroItem`), com a compra, o órgão, o objeto e a marcação `medicamento`. |
| `itens-medicamentos-resultados.csv` | Resultados (fornecedor vencedor) dos itens de medicamentos dessas compras. |
| `resumo-por-pacote.csv` | Linhas brutas por pacote e órgão. |
| `contratos.csv` | Uma linha por contrato (`numeroControlePNCP`), com fornecedor, objeto, valores, assinatura, vigência original e efetiva, termos, rescisão, `link_pncp`, a compra de origem e marcas de vencimento (`vigente`, `vence_em_ate_6_meses`, `vence_em_6_a_12_meses`) em relação à data de referência. |
| `termos-contratos.csv` | Termos aditivos, de apostilamento e de rescisão, com a chave do contrato (`cnpj-ano-sequencial`). |
| `itens-resultados.csv` | Resultados de todos os itens (vencedor, porte, quantidade e valor homologados), junto com a descrição do item e a marcação `medicamento`. |
| `resumo-fornecedores.csv` | Vencedores por CNPJ, sem os resultados cancelados: porte, número de compras e itens, valor homologado e órgãos. |

## Critérios de seleção

Entram as compras em que pelo menos uma destas condições vale:

- `data.orgaoEntidade.cnpj` é um dos CNPJs municipais:
  - 28576080000147: Prefeitura;
  - 31849524000185: Câmara Municipal;
  - 01606604000149: Fundo Municipal de Saúde;
- `data.unidadeOrgao.codigoIbge == 3300308` e `data.orgaoEntidade.esferaId == "M"`. Se essa condição trouxer um CNPJ fora da lista, o script emite um aviso.

Unidades estaduais e federais sediadas na cidade (Governo do RJ, MPRJ, INSS) ficam de fora.

O filtro por CNPJ é necessário porque o PNCP registra 40 das 71 compras da Câmara com o código IBGE de Piraí (3304003), não o de Barra do Piraí.

A mesma compra aparece em vários pacotes, porque a coleta usa `/contratacoes/atualizacao`. O script fica com a versão de maior `dataAtualizacaoGlobal`. Os itens seguem a mesma regra e ficam com a versão do pacote mais recente.

## Resultado (execução de 09/12/2026, pacotes de jan/2025 a out/2026 Q1)

- **Compras:** 472 distintas, a partir de 535 linhas brutas em 45 pacotes.
  - Por órgão: Prefeitura 399, Câmara 71, Fundo Municipal de Saúde 2.
  - Por ano da compra: 2024: 28; 2025: 216; 2026: 226; 2027: 2.
  - Por modalidade: inexigibilidade 197, dispensa 120, pregão eletrônico 101, concorrência eletrônica 47, credenciamento 4, pregão presencial 2, concorrência presencial 1.
- **Itens:** 1.203, sendo 780 materiais e 423 serviços. Todas as compras têm itens no data-package.
  - 23 itens foram classificados como medicamentos.
  - 707 itens têm `temResultado = TRUE` no PNCP, mas só os de medicamentos têm o resultado coletado: 10 linhas, 6 fornecedores.
  - Benefício a ME/EPP: participação exclusiva em 323 itens e cota reservada em 14.
- **Valores:** a soma do valor estimado é R$ 609,2 milhões e a do homologado, R$ 580,5 milhões. Essas somas não servem como gasto do município, porque contam duas vezes as compras republicadas. Por exemplo, a seleção da OS de saúde aparece como 156/2025 e como 160/2025, e a limpeza urbana como 1/2026 e como 162/2026.

### Problemas de qualidade encontrados

- 4 compras de `2025/2 - Fevereiro/QUINZENA-2` e `2025/3 - Março/QUINZENA-2` estão com colunas deslocadas no CSV de origem:
  - `situacaoCompraNome` traz a descrição do amparo legal;
  - `dataPublicacaoPncp` traz o número do processo.

  As compras afetadas são 28576080000147-1-000007/2025, 28576080000147-1-000012/2025, 31849524000185-1-000008/2025 e 31849524000185-1-000009/2025. CNPJ, ano e sequencial estão corretos, então os itens dessas compras foram ligados normalmente.
- Alguns valores vêm em notação científica no CSV de origem (ex.: `5e+05`). Eles são lidos corretamente como número.
- Nos resultados de medicamentos, `localidadeFornecedor` vem vazio. A localização do fornecedor precisa vir da base de CNPJ da Receita Federal.

## Contratos, termos e resultados (coleta de 09/12/2026)

### Contratos

- **Contratos:** 170, todos do tipo "Contrato (termo inicial)", de 117 fornecedores distintos.
  - Por órgão: Prefeitura 108, Câmara 60, Fundo Municipal de Saúde 2.
  - Por ano do contrato: 2023: 1; 2024: 27; 2025: 73; 2026: 69. Não há contratos desses CNPJs publicados no PNCP antes de 2023.
  - Todos trazem `numeroControlePncpCompra`.
    - 134 apontam para compras que estão em `contratacoes.csv`.
    - 36 apontam para compras fora do catálogo: 23 são compras de 2023 e 2024, anteriores ao data-package, e 13 são de 2025 e 2026.
- **Termos:** 55, em 44 contratos: 50 aditivos, 1 apostilamento e 4 rescisões. 27 contratos foram prorrogados por termo.
- **Vigência em 09/12/2026:** 79 contratos vigentes. Desses, 50 vencem em até 6 meses e 16 vencem entre 6 e 12 meses.
- **Valor global:** a soma é de R$ 901,9 milhões. Só a outorga de concessão de 20 anos `28576080000147-2-000007/2026` responde por R$ 775,7 milhões. Sem ela, os contratos vigentes somam R$ 73,0 milhões.

### Como a vigência efetiva é calculada

- O registro do contrato no PNCP mantém a vigência original. As prorrogações aparecem só nos termos.
- O campo `qualificacaoVigencia` dos termos não é confiável: há aditivos com `FALSE` que prorrogam o prazo. Por isso, `dataVigenciaFim_efetiva` é a maior `dataVigenciaFim` entre o contrato e os termos que não são rescisão.
- No termo de rescisão, `dataVigenciaFim` repete a vigência anterior. O encerramento vem da `dataAssinatura` da rescisão, e a vigência efetiva é a menor das duas datas.
- Contratos com vigência original terminando antes de 2024 não tiveram os termos consultados. São 21 contratos, todos de 2023 e 2024, e nenhum deles aparece como vigente.

### Resultados dos itens

- **Itens com resultado:** 720 dos 1.203 itens, em 318 compras, com 734 linhas de resultado. 15 dessas linhas estão canceladas.
  - Os outros 483 itens não têm resultado publicado (HTTP 204).
  - O flag `temResultado` do data-package estava defasado: 707 itens tinham `TRUE`, e só 1 deles ficou sem resultado.
  - Os 10 resultados de medicamentos já conhecidos foram todos recuperados, e apareceu mais 1.
- **Fornecedores vencedores:** 240 distintos. Por porte: ME 146, EPP 7, demais 75, não informado 12.
- **Valor homologado:** R$ 568,5 milhões somados nos resultados não cancelados. Valem as mesmas ressalvas sobre compras republicadas.
- `localidadeFornecedor` continua vazio nos resultados. A localização dos vencedores precisa vir da base de CNPJ da Receita.

## O que conseguimos atender da planilha RDC 7 / RDC 8

Legenda:
- **Sim:** os dados atuais bastam.
- **Parcial:** os dados atuais cobrem parte do que o critério pede.
- **Não:** não temos o dado, ou ele não existe no PNCP.

| RDC | Subcritério | Exigência | Com os dados atuais | Por quê |
|---|---|---|---|---|
| 7 | 7.1 | Dados de contratos: número, objeto, fornecedor, valor, assinatura e vigência | **Sim** | `outputs/contratos.csv` traz os 170 contratos publicados no PNCP pelos três órgãos, com número de controle, objeto, fornecedor (CNPJ e nome), valores inicial e global, assinatura, vigência original e efetiva, e link. Só cobre o que o município publicou no PNCP. |
| 7 | 7.1 | Desempenho dos fornecedores | **Não** | O PNCP não tem esse dado. Ele depende da gestão de contratos do município ou de CEIS/CNEP. |
| 7 | 7.1 | Catálogo de contratos anteriores em formato legível por máquina | **Sim** | `contratos.csv`, `termos-contratos.csv`, `contratacoes.csv`, `itens.csv` e `itens-resultados.csv` formam um catálogo em CSV de contratos (2023 a 2026), compras (jan/2025 a out/2026), itens e vencedores, ligados por `numeroControlePncpCompra`. |
| 7 | 7.1 | Contratos que vencem nos próximos 6 a 12 meses | **Sim** | Em 09/12/2026 são 16 contratos vencendo entre 6 e 12 meses, e mais 50 em até 6 meses. A vigência efetiva considera prorrogações e rescisões. A lista precisa ser regerada com a data de referência desejada. |
| 7 | 7.1 | Contratações previstas para 6 a 12 meses (PCA) | **Não** | Consulta ao PNCP em 09/12/2026 (`/v1/orgaos/{cnpj}/pca/{ano}/quantidade`): só a Prefeitura tem PCA, e só de 2025 (875 itens, R$ 559,0 milhões, publicado em 15/05/2024). Nenhum dos três órgãos tem PCA de 2026 ou 2027. |
| 7 | 7.1 | Usar OCDS quando possível | **Parcial** | `tasks/mapeamento-ocds` já gera OCDS (tender + award), mas só para medicamentos. Agora há dados para estender o mapeamento às 472 compras, aos 1.203 itens, aos resultados (award) e aos contratos e termos (contract). A fase de execução (pagamentos) não existe no PNCP. |
| 8 | 8.1 | Pesquisa sobre barreiras dos fornecedores | **Não** | É dado interno do município. |
| 8 | 8.2 | Ações para ampliar a competição e número de propostas | **Parcial** | Temos, por compra e item, modalidade, modo de disputa, critério de julgamento e benefício ME/EPP (337 itens com exclusividade ou cota). O número de propostas não existe no PNCP, e as ações adotadas são registro interno. |
| 8 | 8.3 | Tipos e número de fornecedores que participam e vencem | **Parcial** | Os vencedores estão completos: 240 fornecedores em 720 itens, com CNPJ, porte (ME 146, EPP 7, demais 75) e natureza jurídica, em `resumo-fornecedores.csv`. Os contratos somam 117 fornecedores. Os licitantes que perderam não aparecem no PNCP, então a parte de "participam" continua sem dado. |
| 8 | 8.4 | Capacitação de fornecedores | **Não** | É dado interno do município. |

Resumo: com contratos, termos e resultados, a parte de dados do 7.1 fica atendida: contratos, catálogo e vencimentos em 6 a 12 meses. O 8.3 fica atendido do lado dos vencedores. Seguem parciais o OCDS (falta estender o mapeamento) e o 8.2 (não há número de propostas). As contratações previstas (PCA) não foram coletadas. Os subcritérios 8.1 e 8.4 e o de desempenho de fornecedores dependem de dados internos do município.

## O que ainda destravaria mais critérios (fora do escopo desta task)

1. **PCA de 2026 e 2027:** o município precisa publicar no PNCP. Com ele publicado, a coleta pelos itens do plano (`/v1/orgaos/{cnpj}/pca/{ano}/{sequencial}/itens`) cobriria as contratações previstas para 6 a 12 meses do 7.1.
2. **Estender o mapeamento OCDS** de `tasks/mapeamento-ocds` às compras, itens, resultados e contratos desta task.
3. **Cruzar os vencedores com a base de CNPJ da Receita** para obter a localização, que vem vazia no PNCP.
