# Daily Vlog 0.2.0 · Validação da compilação 7

Em 14 de dezembro de 2026, o iPhone 16 Pro com iOS 27.2.1 gravou **4K horizontal e 1080p vertical a 60 FPS sem perdas** em duas tomadas curtas. A câmara traseira principal alimentou dois MOV independentes. O ensaio com o iPhone deitado manteve as duas resoluções sem ampliar os recortes.

## Como usar

1. Em **Vídeo**, seleciona a câmara traseira principal **1×** sozinha, com Apple Log desligado.
2. Toca na barra superior com os valores **H** e **V**, ativa **60 FPS · vertical ProRes LT** e toca em **Aplicar**. A opção depende da calibração local do dispositivo.
3. Deita o iPhone de lado antes de começar a gravar para favorecer o detalhe horizontal. A orientação fica fixa durante a tomada.

Reserva cerca de **2 GB por minuto** para o par de originais. A importação automática em Fotos pode duplicar o espaço. Esta é uma estimativa com base nos débitos de vídeo, que variam com o conteúdo. Para usar menos espaço, desativa o perfil LT e escolhe 4K horizontal e 1080p vertical a 30 FPS, ou 50 FPS em PAL. As duas opções passaram em ensaios curtos na compilação 5.

## Resultados no dispositivo

| Posição do iPhone | Duração | Imagens H / V | FPS em cada saída | Maior intervalo | Perdas | Ampliação |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| Vertical | 9,8869 s | 593 / 593 | 59,978 | 16,70 ms | 0 | Horizontal |
| Horizontal | 9,8336 s | 590 / 590 | 59,998 | 16,70 ms | 0 | Nenhuma |

O leitor confirmou uma pista de vídeo e uma de áudio AAC por MOV. A pista H usa HEVC em 3840 × 2160 e a V usa ProRes 422 LT em 1080 × 1920. Os tempos de apresentação aumentaram em todos os fotogramas. Em cada ficheiro, o áudio começou no mesmo instante da imagem e terminou cerca de 0,017 ms antes. Estes valores descrevem as pistas. A latência acústica continua por medir.

O VideoToolbox confirmou aceleração por hardware em ambos os canais. A fila chegou a cinco grupos na vertical e quatro na horizontal, com um limite de oito. Não houve falta de buffers, recusas de escrita, perdas de sensor ou de GPU. O estado térmico e a pressão da câmara eram normais no fim de cada tomada. Os testes eliminaram os quatro MOV temporários e não usaram Fotos.

## Limites e próximos testes

- O par 4K + 4K a 60 FPS perdeu 123 pares na compilação 5. A calibração da compilação 6 excluiu o perfil SDR normal na traseira principal. A compilação 7 conserva essa medição. O perfil LT testado limita a saída vertical a 1080p.
- A via LT conserva a fonte SDR de 8 bits. Não demonstra a fidelidade de Apple Log. Se o iOS remover a cache de calibração, a opção requer uma nova medição com `-AppCamProCheck`, sem câmara ou microfone.
- Continuam por validar uma gravação de pelo menos cinco minutos na versão atual, temperaturas sob carga prolongada, importação dos dois originais em Fotos, modo Foto, pares MultiCam, cor Log e controlos manuais nas várias objetivas.

## Compilação e método

A [execução 49167283585](https://github.com/trydavidqix/DailyVlog/actions/runs/49167283585) gerou o IPA Release para iPhone ARM64 na [revisão c52a958](https://github.com/trydavidqix/DailyVlog/commit/c52a95894ff43b06aa98bba33f3c46b61605f20b). Xcode 26.6, SDK iOS 26.5 e mínimo iOS 17. Passaram os 53 testes no simulador iPhone 17 Pro com iOS 26.5, sem falhas nem testes ignorados. A cópia assinada foi instalada por USB sobre a versão existente. O ensaio físico usou os argumentos `-AppCamCameraCheck -AppCamProVideo` com autorização e início manual em cada tomada.

O [protocolo da 0.2.0](V0.2.0.md) documenta as configurações anteriores. O [diagnóstico](../App/Diagnostics/CameraTrial.swift) lê as amostras e elimina os ficheiros. A [seleção de codificadores](../App/Recording/RealtimeEncoder.swift) usa medições locais. Os resultados dizem respeito à revisão indicada e ao dispositivo testado.
