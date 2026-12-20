# Daily Vlog 0.3.0 — build 24

## Prévia e gravação

O visor envia a renderização do Core Image a uma fila serial por monitor. Cada fila admite até dois trabalhos. Se ambos estiverem ocupados, o próximo quadro do visor pode ser descartado sem bloquear o fluxo que grava os arquivos.

O medidor de apresentação do Metal funciona durante gravações iniciadas pela interface, inclusive após abrir o aplicativo pelo ícone. Cada saída tem um relatório separado por tomada, parte e câmera. As pausas voluntárias ficam fora da medição. O relógio de apresentação mede os intervalos entre imagens exibidas. A cadência do arquivo é verificada separadamente.

## Diagnóstico local

O diretório `Library/Caches/PreviewTiming` guarda até 32 relatórios numéricos. O iOS pode limpar esse cache. Os relatórios não guardam imagens ou som. Eles incluem a média calculável pelos intervalos e duração, a maior pausa, sua posição e contadores de intervalos acima de 50,5 e 100,5 ms. Só os primeiros 180 intervalos são detalhados.

Em testes pelo Mac, `-AppCamPreviewProbe` também mede a espera e `-AppCamTenSecondLimit` encerra cada tomada após dez segundos. Nenhum desses argumentos inicia gravação. Para voltar à duração livre, encerre o processo de teste e abra o aplicativo normalmente.

## Inventário

Os vídeos antigos foram removidos manualmente para liberar espaço no iPhone. Antes da instalação, o Mac verificou os nove arquivos atuais, incluindo quatro MOV. Nenhuma restauração foi solicitada.

## Resultados de 20/12/2026

Passaram 126 testes de núcleo e 35 testes do gravador no Mac. O controle remoto de toque não conseguiu usar a câmera em atividade. Uma cópia temporária do build 24 no Mac acrescentou contagem regressiva visível e cancelável para acionar o fluxo normal de gravação em primeiro plano. Não recebeu o argumento de medição da espera. Após as duas tomadas, foi reinstalado e aberto o build normal, sem disparo automático e sem limite de duração. Os oito MOV conservaram nome, tamanho e data de modificação.

| Tomada física | Quadros salvos por saída | Apresentações por visor | FPS do visor | Maior intervalo no visor | Maior diferença A/V nas extremidades |
|---|---:|---:|---:|---:|---:|
| Duplo, 10,00 s | 300 | 298 em 9,885 s | 30,05 | 66,68 ms | 0,017 ms |
| Principal + frontal, 10,07 s | 302 | 301 em 9,985 s | 30,05 | 50,01 ms | 6,566 ms |

O Duplo teve um intervalo acima de 50,5 ms por visor, cerca de 0,17 s após o início da medição. Nenhum visor passou de 100 ms durante essas tomadas. Os contadores iniciam e terminam com a interface no estado de gravação, por isso o número de apresentações pode diferir do número de quadros do arquivo. Em espera, numa abertura anterior, ainda houve uma pausa de 188 ms.

Os quatro H.264 foram salvos em 1080p30 normal. O FFprobe mediu até 33,367 ms entre quadros. Não houve perdas reportadas, lacunas ou repetições consecutivas exatas nas imagens reduzidas. PCM a 48 kHz idêntico byte a byte em cada par, sem cortes ou saturação. Picos de −16,28 e −25,17 dBFS. O teste verifica as linhas de tempo, sem comprovar sincronia labial.

A traseira ficou quase preta nos dois testes. Na análise em cinza de 8 bits, as imagens reduzidas da traseira não passaram de 16 em 255. A frontal atingiu 253. A causa permanece incerta. Essas cenas não bastam para validar fluidez de movimento, enquadramento ou detalhe sob iluminação normal.

## Repetição com luz e movimento em 20/12/2026

| Tomada em 1080p30 normal | Quadros por arquivo | Apresentações por visor | FPS do visor | Maior intervalo no visor |
|---|---:|---:|---:|---:|
| Duplo, 10,034 s | 301 | 298 em 9,918 s | 29,94 | 83,35 ms |
| Principal + frontal, 10,100 s | 303 | 302 em 10,035 s | 29,99 | 50,01 ms |

A imagem traseira voltou ao normal nas duas tomadas. Amostras do início, meio e fim mostram detalhes e movimento. A mediana da luminância dos pixels da traseira foi de 131 e 142 em Duplo e 115 em Principal + frontal, na escala de 0 a 255. Nenhum quadro ficou inteiramente escuro. O teste não isola a causa do escurecimento anterior.

No Duplo, os dois visores tiveram um único intervalo de 83,35 ms perto de 1,15 s, seguido por 16,7 ms. Em Principal + frontal, nenhum intervalo passou de 50,5 ms. A mediana dos 180 primeiros intervalos foi 33,34 ms nos quatro visores.

Nos quatro vídeos, o maior intervalo entre quadros foi 33,367 ms. Nenhuma perda, repetição consecutiva exata ou faixa preta persistente detectada. PCM idêntico em cada par, sem cortes ou saturação. A maior diferença A/V nas extremidades foi 0,017 ms em Duplo e 9,634 ms na frontal, sem deriva relevante. Não houve redução térmica. Terminada a sessão temporária, o build normal foi reinstalado e aberto sem argumentos de teste. Os 12 MOV conservaram nome, tamanho e data de modificação.

## Teste prolongado do Duplo em 20/12/2026

O teste foi encerrado a pedido do usuário antes dos 30 minutos. O controle remoto de toque estava indisponível com a câmera em uso. A troca para Ajustes encerrou a tomada aos 18 min 12,562 s e o aplicativo marcou interrupção da câmera. Nenhuma tomada prolongada de Frente + atrás foi iniciada.

- Perfil 1080p30 normal durante toda a gravação, sem Eco. Estado térmico do iOS e pressão da câmera passaram de normal para moderado após cerca de 28 s e permaneceram moderados até o fim. A tela indicou Eco depois da interrupção, já em espera.
- Os dois visores entregaram 32.773 apresentações em 1.092,405 s, média de 30,00 fps. Houve 60 intervalos acima de 50,5 ms no horizontal e 53 no vertical. Máximo de 66,68 ms em ambos. Nenhum acima de 100 ms.
- O AVAssetReader releu os dois MOV. Cada arquivo contém 32.776 quadros com tempos de apresentação idênticos entre as saídas, sem lacunas ou timestamps repetidos. Maior intervalo de 33,367 ms.
- Ambas as saídas têm o mesmo PCM a 48 kHz, com 52.439.191 amostras, sem lacunas internas. Começaram junto com a imagem, mas faltam 78,78 ms de áudio ao final. O aviso ocorreu ao encerrar por interrupção e não estabelece deriva gradual. A exportação automática para Fotos não consta como concluída.
- O build normal voltou a abrir sem argumentos de teste. Os 14 MOV, incluindo o novo par, mantiveram nome, tamanho e data após a atualização.
