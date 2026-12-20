# Daily Vlog · Continuidade do AppCam

Em 18/12/2026 a main local avançou por fast-forward para [a6d1ef3](https://github.com/trydavidqix/DailyVlog/commit/a6d1ef30fca76c60e04d099f7bc0fefa9dad1a77). O código da branch de fase 3 já era idêntico ao da integração.

| Etapa | Alterações integradas | Referência |
| --- | --- | --- |
| 0 | Consolidação da versão 0.3.0, análise de cena, voz e cadência | 0312e70 |
| 1 | Revisão de tomadas, projetos, matiz, lanterna e espelhamento frontal | 4e453bd |
| Testes | Contagem final, detalhes de falhas, tempo limite e cadência de escrita | PRs 2 a 5 |
| 2 | Timelapse e composição de duas câmeras | 58c284a |
| 3 | HDR e ProRes 422 HQ em 4K com verificação de capacidade | 63d3eec |

## Evidência da revisão

A [execução 50361058545](https://github.com/trydavidqix/DailyVlog/actions/runs/50361058545) usou Xcode 26.6 e SDK 26.5. Passaram 96 testes do simulador, com zero falhas. O número 15 identifica a execução do fluxo. O aplicativo ainda informa 0.3.0 build 9. Use o commit para distinguir versões.

O IPA arm64 sem assinatura foi conferido no Windows com Scripts/verify-ipa.py e o SHA-256 publicado no artefato. A cópia local fica em .build-local/run-50361058545/AppCam-unsigned.ipa, fora do Git.

SHA-256 do IPA sem assinatura — 083f130ed1a5fc3469cce7a083c6d8a634dc2902c7c059b339a6f854b9648d90

## Instalação verificada em 18/12/2026

O Mac com Xcode 26.3 assinou a revisão a6d1ef3. A equipe e os direitos coincidem com os do pacote anterior. O perfil Apple Development vence em 20/12/2026 às 19h37 UTC. O devicectl confirmou a atualização de dev.appcam.ios no iPhone 16 Pro com iOS 27.2.1 via USB, sem desinstalação. A consulta de apps retornou vazia. A confirmação vem do recibo de instalação e do pacote assinado.

O backup de Documents e o manifesto backup-sha256.json ficaram no Mac. A segunda leitura após a instalação confirmou hashes idênticos nos 59 arquivos, incluindo 38 MOV, 2 JPG e 19 JSON, totalizando 4.596.003.598 bytes. Removida apenas a segunda cópia temporária.

A abertura e o teste de palmas do build 9 foram concluídos. A revisão instalada passou a ser o [build 10](BUILD-10.md).

O [build 11](BUILD-11.md) substituiu o build 10. Integridade dos 81 arquivos confirmada.

O [build 12](BUILD-12.md) substituiu o 11. Pendente aplicar ProRes HQ e validar a primeira gravação.

[Build 13](BUILD-13.md) instalado e aberto. Inventário de formatos lido no aparelho. Pendente gravação vertical HQ.

[Build 14](BUILD-14.md) instalado. Pendente observar o retorno automático em um ciclo térmico físico.

[Build 15](BUILD-15.md) instalado. Pendente comparar duração e níveis de pressão em tomada real.

[Build 17](BUILD-17.md) instalado e aberto em 20/12/2026. A prévia tem os modos flutuante e dividido. Pendente calibrar 1080p30 e 1080p60 no aparelho.

[Build 20](BUILD-20.md) instalado e aberto em 20/12/2026. Imagem confirmada em Duplo. Pendente verificar a prévia com frontal e traseira após a recuperação.

[Build 21](BUILD-21.md) instalado e aberto em 20/12/2026. Os dois modos gravaram no 20. Corrigidos o recorte com barras e o limite de cadência do visor HD. Pendente medir o resultado em novas gravações.

[Build 22](BUILD-22.md) instalado em 20/12/2026. As quatro saídas do 21 não apresentaram faixas ou perdas detectáveis. Confirmada a prévia 0,5× + frontal. Pendentes a cadência durante a gravação no 22 e a troca manual da lente antes de gravar.

[Build 23](BUILD-23.md) instalado em 20/12/2026. Perfil inicial 1080p30, atalhos de 60 fps e 4K, aviso curto e atualização do visor por par de imagens. Os 82 MOV foram preservados. O diagnóstico de prévia separa a espera das tomadas. Pendente conferir as próximas gravações físicas.

Conferência física do 23 em 20/12/2026. Duplo e Frente + atrás em 1080p30 sem perdas detectadas nos arquivos. Faltam métricas do visor durante as tomadas. A biblioteca interna agora lista só os quatro MOV novos. O backup dos 82 anteriores segue no Mac. Ver [medições e inventário](BUILD-23.md).

[Build 24](BUILD-24.md) instalado e aberto em 20/12/2026. A exclusão dos vídeos antigos foi intencional. Medição automática do visor por tomada validada nas duas gravações de teste, sem perdas detectáveis nos arquivos. A imagem traseira ficou quase preta. Pendente conferir com a traseira iluminada e em movimento. Oito MOV presentes após reinstalar a versão normal.

Repetição do [build 24 com luz e movimento](BUILD-24.md) em 20/12/2026. Traseira normal nos dois modos. Uma pausa de 83 ms na prévia Duplo, sem perdas detectadas nos arquivos. Doze MOV preservados após voltar à versão normal.
