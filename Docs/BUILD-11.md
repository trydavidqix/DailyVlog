# Daily Vlog 0.3.0 · Build 11

## Correção do início em ProRes 422 HQ

No iPhone 16 Pro com iOS 27.2.1, o build 10 registrou 653 de 655 quadros nos dois arquivos. Os tempos passaram de 66,7 a 166,7 ms. O diagnóstico marcou dois pares recusados com a fila de Metal cheia. A análise anterior mostrou áudio contínuo e nenhuma perda no sensor nessa tomada.

O build 11 prepara os dois escritores ao receber o primeiro pacote de áudio. O primeiro quadro elegível ainda estabelece a origem comum das sessões. O aplicativo só pede superfícies depois de abrir as sessões.

No primeiro segundo do perfil ProRes HQ, a fila de Metal mantém o limite de três trabalhos e aceita até três pares adicionais em espera. Cada entrada conserva o buffer da câmera, a composição e os tempos originais. A fila retoma em ordem quando um trabalho termina. Se faltar uma superfície, tenta novamente após 5 ms, sem escrever parcialmente o par. A pausa e a parada aguardam também a fila de espera dentro do limite de fechamento existente. A sobrecarga persistente continua contabilizada e pode causar perdas. Não há interpolação de imagem, cópia do último quadro ou ajuste artificial de áudio.

## Reprodução

O teste testProResStartupBurstPreservesEveryPTSThroughImmediateStop envia cinco pares de uma vez em uma fila serial, impedindo o retorno das conclusões de Metal antes do quinto quadro. Em seguida pede a parada e confere cada MOV, a pista de áudio e os cinco tempos de apresentação. O teste usa uma superfície sintética 3840 × 2160 e a orientação de retrato da tomada original.

Para validar no iPhone, usar a câmera principal na mesma orientação, com 4K horizontal e 1080p vertical ProRes HQ a 30 FPS. Comparar os primeiros intervalos com 33,33 ms, contar os quadros de cada pista e verificar perdas de GPU, áudio, pausas e sincronismo. Repetir com a câmera deitada para testar o caminho sem ampliação horizontal.

## Evidências de 18/12/2026

O mesmo teste executado no Mac com o código do build 10 reproduziu os dois pares rejeitados. A versão final do build 11 passou na suíte nativa e em três repetições isoladas desse teste. Os cinco quadros chegaram às duas pistas de vídeo nos tempos previstos, mesmo com parada imediata.

- SwiftPM no Mac passou 69 testes, incluindo limite da fila, ordem, cancelamento e transição após o primeiro segundo. A primeira execução identificou um rótulo mal codificado. A fonte foi corrigida antes da compilação final.
- XCTest nativo no Mac, usando AVFoundation e Metal, passou 27 testes. O perfil de saída do ensaio é ProRes HQ 3840 × 2160 e 1080 × 1920 a 30 FPS. Não foi executada a suíte do simulador iOS neste build.
- Release arm64 compilado com Xcode 26.3 e instalado via USB sobre o build 10, com o mesmo identificador e direitos. Perfil válido até 20/12/2026 às 19h37 UTC. Sem publicação.
- SHA-256 do IPA sem assinatura instalado após assinatura local — ef3c72340a536bf1ad04c45ddf2fd3e44324f21587fb07e7c9a361cd53be0907.
- SHA-256 do IPA assinado — ce2cc70dc047fbbf13240fdbdc88a46e9f7324015fe1707831aaca4d29d19cfb.

O backup anterior à atualização está no Mac. A conexão caiu durante a primeira cópia. Na retomada, arquivos de mídia anteriores com tamanho, data e hash compatíveis foram reaproveitados do backup do build 10. O inventário foi verificado novamente antes de instalar. Os 81 arquivos de Documents somaram 9.764.909.107 bytes (52 MOV, 2 JPG e 27 JSON).

Após instalar, a nova cópia USB confirmou SHA-256 idêntico para todos os 81 arquivos. O iOS bloqueou a abertura remota com a tela travada. Pendente validar a captura física.
