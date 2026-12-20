# Daily Vlog 0.3.0 — build 22

## Duas tomadas do build 21 em 20/12/2026

O FFprobe mediu os tempos dos pacotes nos quatro MOV originais. A decodificação com FFmpeg em luminância a 320×180 ou 180×320 permitiu comparar os 1.172 quadros, procurar bordas pretas persistentes e identificar repetições exatas consecutivas.

| Modo | Arquivos a 30 fps | Quadros por arquivo | Duração | Maior diferença A/V nas extremidades |
|---|---|---:|---:|---:|
| Duplo | 3840×2160 HEVC e 1080×1920 H.264 | 402 | 13,400 s | 0,017 ms |
| Frente + atrás | 1920×1080 e 1080×1920 H.264 | 184 | 6,133 s | 6,259 ms |

Nenhuma faixa preta persistente, repetição exata ou lacuna detectada. O maior intervalo entre quadros foi 33,367 ms. A diferença máxima entre os tempos de apresentação das duas câmeras foi 6,95 ms. Em Duplo os tempos coincidiram. O horizontal em 4K usou ampliação do recorte.

Os dois áudios de cada par são idênticos após decodificação. PCM a 48 kHz, sem descontinuidades nem saturação. Picos de −28,15 e −27,30 dBFS, respectivamente. Na frontal, o áudio começou 6,25 ms antes do vídeo. Não houve deriva relevante. Os tempos não comprovam sincronia labial. Sem nova gravação de tela, a cadência do visor durante essas tomadas é desconhecida.

## Mudanças do build 22

- Frente + atrás mostra o quadro completo de cada arquivo. A borda branca delimita o quadro e o sensor pode preencher o exterior com imagem escurecida. Esse exterior fica fora do gravador. O foco usa as coordenadas do quadro gravado.
- Ao trocar de câmera ou de proporção em Frente + atrás, o app redefine o zoom. Antes de gravar, toque em 0,5× ou 1× para escolher a lente traseira disponível. Tocar na lente atual remove o zoom adicional. Fechar a pinça a partir de 1× na traseira também solicita a lente mais aberta. O app mantém as lentes fixas durante a tomada.
- Para gravar horizontalmente com o aparelho em pé, o quadro continua sendo um recorte do sensor. A ultra-angular amplia o campo de visão, sem acrescentar pixels ao sensor.
- Em 4K SDR comum a 30 fps, sob carga normal ou elevada, o visor reduz a resolução e busca 30 fps. A cadência do gravador é independente. ProRes, HDR, Log e pressão séria mantêm seus limites.
- Para medir o visor sem gravar, inicie com `-AppCamPreviewProbe`. O argumento adicional `-AppCamWidePair` solicita ultra-angular com frontal se disponível. O app registra até 180 tempos de apresentação do Metal por visor e rota em `tmp/monitor-*.json`. Aberturas comuns não ativam esse diagnóstico.

## Validação do build 22

No Mac, passaram 123 testes do núcleo e 34 do gravador. O build Release arm64 foi assinado e instalado sobre o 21. Backup verificado antes da instalação. Os 120 arquivos em Documents mantiveram nome, tamanho e data de modificação após a instalação. Os 78 MOV continuaram intactos segundo esses critérios após as aberturas.

No iPhone 16 Pro, cada medição abaixo inclui 180 apresentações por visor, sem gravação ativa. Os números medem a apresentação pelo Metal. Não medem o conteúdo de cada quadro do sensor.

| Prévia | FPS H / V | Maior intervalo H / V |
|---|---:|---:|
| 0,5× + frontal, primeira abertura | 29,99 / 29,99 | 50 / 50 ms |
| Duplo 4K + 1080p | 28,83 / 28,98 | 175 / 175 ms |
| 0,5× + frontal, segunda abertura | 29,34 / 29,66 | 83 / 67 ms |

O pico de 175 ms ocorreu entre a segunda e a terceira apresentação. Excluindo as 15 primeiras, Duplo atingiu 29,81 / 29,99 fps, com máximos de 67 / 50 ms. A interface apresentou os botões 0,5× e 1×. A rota ativa confirmou a ultra-angular com a frontal. A seleção via gesto, a transição pelos botões e a prévia durante uma gravação no build 22 ainda precisam de validação física.

## Novas gravações do build 22 em 20/12/2026

| Tomada | Duração | Quadros por arquivo | Maior diferença A/V nas extremidades | Pico |
|---|---:|---:|---:|---:|
| Duplo, principal, 4K HEVC + 1080p H.264 | 24,434 s | 733 | 0,030 ms | −6,20 dBFS |
| Ultra-angular + frontal, 1080p H.264 | 10,634 s | 319 | 2,217 ms | −7,79 dBFS |

O FFprobe mediu intervalo máximo de 33,367 ms a 30 fps. A análise dos 2.104 quadros reduzidos não detectou repetições consecutivas exatas nem bordas pretas persistentes. Os recibos não registraram perdas ou rejeições. O PCM a 48 kHz foi idêntico byte a byte em cada par, sem cortes ou saturação. Na frontal o áudio adiantou 2,20 ms no início e 2,217 ms no fim. Diferença máxima entre os tempos dos dois vídeos de 3,45 ms.

O print de 13h11min15s mostra Duplo, 1× e o aviso de ampliação horizontal. Com o sensor 3840×2160 em pé, o recorte 16:9 usa no máximo cerca de 2160×1215 antes de gerar o arquivo 3840×2160. O recibo também marca ampliação do vertical em algum momento. A marcação é cumulativa, sem duração registrada.

O alinhamento de pontos da cena na traseira ultra-angular indicou ampliações relativas próximas de 2× em 1,5, 6 e 8,5 s e retorno próximo da escala inicial em 2,5, 7 e 9 s. Essa medida inclui movimento da câmera. Não identifica o gesto usado. A frontal não mostrou saltos equivalentes. A medição do Metal por rota terminou antes das gravações. Houve um intervalo de 146 ms na prévia Duplo antes da tomada. Intervalos que incluem troca de rota não demonstram congelamento. A fluidez do visor durante a gravação continua pendente.
