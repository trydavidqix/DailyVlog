# Daily Vlog 0.3.0 — build 21

## Evidência do build 20

Em 20/12/2026, dois takes novos no iPhone produziram quatro MOV. A gravação de tela de 30,37 s mostra trechos dos dois modos. O formato vertical selecionado foi 9:16.

| Modo | Duração | Quadros por arquivo | Maior intervalo entre quadros | Diferença máxima entre os tempos dos vídeos |
|---|---:|---:|---:|---:|
| Duplo | 17,967 s | 539 | 33,367 ms | 0 ms |
| Frente + atrás | 7,934 s | 238 | 33,367 ms | 4,734 ms |

O FFprobe confirmou 1080p30 H.264. Os dois pares têm áudio PCM idêntico entre as saídas a 48 kHz. Os picos foram −24,0 e −33,2 dBFS, sem amostras saturadas. Não houve saltos de cadência ou repetições exatas detectadas nas imagens reduzidas. Esses dados não medem sincronismo labial.

Cada arquivo horizontal continha 656 colunas pretas de cada lado e 608 colunas úteis. A geometria corresponde a encaixar o quadro vertical inteiro no horizontal. Não há registro do gesto ou controle que ativou esse recorte. O estado podia passar de Duplo para Frente + atrás quando a lente principal continuava a mesma.

Os dois recibos registraram Eco e pressão séria logo no início. O visor tinha limite de 12 FPS. Entre 0,5 e 7,2 s e entre 18,8 e 25,9 s da captura de tela, a diferença média absoluta de luminância em áreas da imagem indicou cerca de 10 mudanças por segundo, com intervalos de até 183 ms. Essa medição depende de movimento na cena.

## Alterações

- O recorte de gravação normal tem mínimo de 1× na interface e na composição, antes do envio aos visores e aos codificadores. O ensaio de laboratório ainda pode solicitar barras explicitamente.
- A câmera em pé precisa recortar a parte central para preencher 16:9. Com sensor de vídeo em 1920 × 1080, a área útil para esse recorte é aproximadamente 1080 × 608. A ampliação para 1920 × 1080 não recupera o detalhe perdido.
- Em HD, o visor busca 30 FPS, reduz a escala antes de reduzir a cadência e evita redesenhar a mesma imagem. A proteção crítica e os limites de gravação continuam ativos.
- A validação física exige repetir os dois modos com movimento e conferir as bordas, o tempo entre quadros e a pressão térmica. A meta de atualização do visor não equivale a uma medição no aparelho.

## Verificação em 20/12/2026

Passaram 121 testes do núcleo e 33 de gravação no Mac, incluindo um ensaio Metal com entrada de 1920 × 1080, rotação de 90° e zoom inicial de 0,31640625. O teste verificou luminância nas colunas extremas e na posição das barras antigas.

O devicectl confirmou a atualização por USB e a abertura no iPhone 16 Pro. Todos os 114 arquivos mantiveram nomes, tamanhos e datas após a instalação. Os 74 MOV permaneceram no inventário após abrir o app. No modo Duplo, a prévia horizontal mostrou imagem à esquerda, ao centro e à direita. Ainda falta repetir as tomadas no build 21.
