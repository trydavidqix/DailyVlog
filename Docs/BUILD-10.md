# Daily Vlog 0.3.0 · Build 10

## Motivo

No build 9 do iPhone 16 Pro com iOS 27.2.1, a gravação de 11,33 s em ProRes HQ apresentou 338 quadros por arquivo e um intervalo inicial de 100 ms. As 544.014 amostras de áudio a 48 kHz coincidiram nos dois vídeos. Quatro palmas alcançaram o limite de PCM de 16 bits. O vídeo horizontal 4K foi ampliado com o telefone em pé.

## Alterações

- A fila de entrega recebe áudio e vídeo em ordem enquanto a fila de processamento abre os gravadores. Há limites de cinco quadros e 24 pacotes de áudio aguardando processamento. Os tempos do sensor continuam originais. A fila pode absorver uma demora breve. Não interpola imagens perdidas na origem.
- O limitador estéreo atua no PCM de 16 bits ou ponto flutuante de 32 bits antes da codificação AAC, com ou sem realce de voz. Mantém o ganho até amplitude 0,5 e comprime picos suavemente abaixo de 0,7 sem alterar o relógio. Saturação no microfone antes da entrega à aplicação é irreversível.
- A abertura padrão usa 1080p30 nas duas saídas. Uma fonte UHD permite os dois recortes em Full HD a 1×. Se um recorte 4K exigir ampliação, o app pede confirmação. Para preservar a resolução horizontal do perfil ProRes HQ, use o telefone deitado, sem zoom ou correção de horizonte. A alternativa 1080p30 prepara a câmera para nova conferência antes de gravar.

## Ensaio físico pendente

Repetir a tomada de palmas com os mesmos ajustes, agora com a câmera deitada. Comparar a cadência inicial, os picos PCM, o alinhamento das palmas e os avisos de ampliação. Repetir em pé no perfil padrão. Não inferir desempenho físico dos testes de simulador.

## Resultado em 18/12/2026

- Xcode 26.3 no Mac, Release arm64 compilado e assinado localmente. SHA-256 do IPA sem assinatura 3db8a808b42d55ce58a525074f8e600f493adf05e45280597ca6dc4a33bf5ee3.
- SwiftPM no Mac passou 67 testes. XCTest no simulador iPhone 17 Pro com iOS 26.2 passou 97 de 98. Em testLiveWriterMaintainsIndependentRealSamplesAndSharedAudio, a fila horizontal recusou cinco quadros, com 19 de 24 horizontais e 8 de 12 verticais. A transferência USB ocorreu em paralelo. Não foi determinada a causa. A primeira repetição não encontrou destino. A segunda foi cancelada devido à sobrecarga do Mac. Não há reteste aprovado.
- Instalação por USB sobre dev.appcam.ios e abertura confirmadas pelo devicectl no iPhone 16 Pro com iOS 27.2.1. Backup privado no Mac. Os 63 arquivos de Documents somaram 6.218.041.550 bytes. A segunda leitura confirmou SHA-256 idêntico em 40 MOV, 2 JPG e 21 JSON. Removida a cópia temporária posterior.
- O perfil vence em 20/12/2026 às 19h37 UTC. A instalação é local e não houve publicação. Ainda falta repetir as palmas e validar a cadência física, inclusive 60/30 FPS.
