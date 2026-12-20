# Daily Vlog 0.3.0 — build 15

## Diagnóstico

Na tomada deitada do build 14, o par ProRes HQ durou 28,934 s com 868 quadros por arquivo. O registro indicou pressão térmica ou da câmera. Nenhuma perda, recusa de quadro ou falha de compressão foi registrada. Não havia temporizador de 29 s. A política usava o maior nível entre sistema e câmera, sem guardar os valores separados. Ao atingir o nível elevado, fechou o par e reconfigurou a câmera em Eco. A diferença de horários sugere uma pausa de 0,65 s, sem precisão de quadro.

## Mudanças

- ProRes HQ em gravação usa prévia de 15 fps em carga normal, 10 fps em moderada e 6 fps em elevada. Em telas de escala 3×, os visores pedem respectivamente 2×, 1,5× e 1,5×. O gravador mantém a cadência original.
- Com seguimento desligado, a análise de luz em HQ tem intervalo mínimo de 0,75 s ou 1,5 s conforme a carga. Com seguimento, usa o modo de menor custo.
- Em HQ, dispensa a suavização espacial adicional em pouca luz e evita os modos cinematográficos de estabilização. Pode haver mais ruído ou movimento. Estabilização padrão continua disponível quando suportada.
- O caminho Metal usa leitura direta por coordenadas inteiras para rotações exatas de planos de vídeo 8 bits 4:2:0 sem mudança de escala, espelhamento ou filtro.
- Cada segmento registra em pressureHistory os picos e as últimas leituras de sistema e câmera, além do instante da primeira pressão elevada em segundos de vídeo. Níveis 0 a 3 correspondem a normal, moderada, elevada e crítica. A proteção por pressão elevada ou crítica permanece ativa e pode interromper a continuidade.

## Validação física pendente

Repetir com a câmera principal deitada antes de gravar, 1×, 4K horizontal e HD vertical ProRes HQ a 30 fps. Comparar tomadas de pelo menos 60 s com iluminação, alimentação, brilho e temperatura inicial semelhantes. Inspecionar perfis, quantidade de pares, duração, quadros, áudio e pressureHistory. Sem provocar superaquecimento.

## Resultados

Passaram 77 testes de núcleo e 28 audiovisuais no Mac. O teste Metal cobre rotações exatas e recortes. Instalado por USB sobre o 14. Backup no Mac. Os 102 arquivos, incluindo 66 MOV, mantiveram caminhos, tamanhos e datas. Perfil HQ H 4K e V 1080p a 30 fps preservado. Assinatura de desenvolvimento válida até 20/12/2026 às 19h37 UTC.
