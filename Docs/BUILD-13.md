# Daily Vlog 0.3.0 — build 13

## Limite da captura

Dois recortes preenchendo integralmente 3840 × 2160 e 2160 × 3840 da mesma imagem exigem ao menos 3840 pixels nos dois eixos. A contagem de megapixels de fotografia não demonstra essa capacidade em vídeo. Com 3840 × 2160 a 1×, sem rotação adicional, o recorte transversal tem cerca de 1215 × 2160 pixels, suficiente para 1080 × 1920. Em pé os eixos se invertem.

O app consulta AVCaptureDevice.formats antes de aplicar os limites de memória do seletor. O relatório Library/Caches/VideoFormats13.json lista por lente as dimensões que admitem AVCaptureVideoDataOutput a 30 e 60 fps. Não inclui mídia nem identificadores. A lista inclui formatos independentemente da cor e da compatibilidade do encoder. Não é uma certificação de gravação sustentada.

## Uso

Em Saídas, ativar ProRes HQ, escolher a saída 4K e tocar em Aplicar. A ativação sugere o eixo alinhado à orientação. A preferência anterior continua válida. Se houver aviso de ampliação, é possível preparar o perfil invertido quando disponível e então pressionar gravar de novo. A seta no visor indica o tamanho aproximado do recorte antes da ampliação. O zoom óptico, o processamento interno do iPhone e a estabilização não são medidos por esse cálculo.

O perfil em pé grava 2160 × 3840 e 1920 × 1080. Deitado, grava 3840 × 2160 e 1080 × 1920. Ambos usam ProRes 422 HQ a 30 fps. A proteção contra perda no início e a confirmação de perfil do build 12 permanecem ativas.

Referências: [AVCaptureDevice.formats](https://developer.apple.com/documentation/avfoundation/avcapturedevice/formats) e [iPhone 16 Pro](https://support.apple.com/en-us/121031).

## Validação no iPhone 16 Pro

Build instalado e aberto via USB. Na principal, ultra, tele e frontal, a maior dimensão de vídeo por eixo curto foi 4032 × 3024 a 30 fps e 3840 × 2160 a 60 fps. Nenhuma combinação chega a 3840 nos dois eixos. A enumeração não muda o formato ativo para 4032 × 3024. O fluxo prioriza 3840 × 2160. No Mac passaram 72 testes de núcleo e 28 audiovisuais. Falta a primeira tomada física no novo perfil vertical. Backup verificado no Mac. Os 90 arquivos mantiveram caminhos, tamanhos e datas após a atualização. Perfil válido até 20/12/2026 às 19h37 UTC.
