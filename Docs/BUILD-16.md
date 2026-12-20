# Daily Vlog 0.3.0 — build 16

## Escolha de codec

O build 15 fechou o primeiro par após 43,201 s quando o sistema atingiu pressão térmica elevada e a câmera ainda estava em pressão moderada. O app iniciou outro par em Eco. Para reduzir a carga de escrita desde o início, o build 16 usa ProRes 422 LT nos dois MOV a 30 fps. A saída 4K pode ser horizontal ou vertical. A outra é 1080p. A origem continua SDR de 8 bits.

| Codec | 4K + HD a 30 fps | Estimativa sem áudio | Amostra de 3 s no Mac |
|---|---:|---:|---:|
| ProRes 422 HQ | 884 + 220 Mb/s | 8,28 GB/min | origem |
| ProRes 422 | 589 + 147 Mb/s | 5,52 GB/min | 250.955.286 bytes |
| ProRes 422 LT | 410 + 102 Mb/s | 3,84 GB/min | 180.506.110 bytes |

Taxas nominais do [Apple ProRes White Paper, apêndice, p. 20](https://www.apple.com/final-cut-pro/docs/Apple_ProRes_White_Paper.pdf#page=20). No Mac, AVAssetReader e AVAssetWriter recodificaram os mesmos 90 quadros iniciais de cada MOV HQ do build 15, sem áudio. Queda de 28,1% nos bytes de LT frente ao 422 na amostra. O teste não mede autonomia, temperatura nem fidelidade de uma captura original. LT comprime mais e pode perder detalhes. A importação em Fotos pode duplicar o armazenamento.

## Comportamento

- No primeiro início, a escolha HQ anterior passa para LT no mesmo eixo. Em Saídas, o seletor permite voltar a HQ. O modo misto de 60 fps continua usando HEVC no horizontal e LT no vertical.
- O app valida o par de codificadores na configuração e o codec dos arquivos após salvar. LT usa o mesmo buffer inicial do HQ. Os dois lados mantêm os tempos de captura e áudio originais.
- Durante uma gravação LT estável, a prévia usa 12, 8 ou 3 fps. Se somente o sistema chega ao nível elevado, a prévia perde resolução e os MOV continuam abertos. O histograma e a detecção de pessoas são suspensos nesse nível.
- A proteção de início continua ativa. Pressão elevada da câmera, perda de cadência, memória, pouco espaço ou nível crítico ainda podem forçar redução ou parada. Não há garantia de duração. Referências da Apple sobre [temperatura elevada](https://developer.apple.com/documentation/foundation/processinfo/thermalstate-swift.enum/serious) e [pressão na câmera](https://developer.apple.com/documentation/avfoundation/avcapturedevice/systempressurestate-swift.class/level-swift.struct/serious).

## Teste físico pendente

Com o iPhone deitado e frio, câmera principal a 1× e LT horizontal confirmado, gravar 65 a 90 s com uma palma visível no início e no fim. Conferir um único par, FourCC apcs, dimensões, sequência de tempos, áudio e pressureHistory. Comparar com o build 15 em condições semelhantes.

## Validação de bancada

As suítes finais passaram em 80 testes de núcleo e 29 de AVFoundation/Metal no Mac. O ensaio adicional usa quadros sintéticos, áudio senoidal a 48 kHz, relógio de vídeo de 30 fps e espera pela conclusão do trabalho na GPU. Essa espera permite que o ensaio demore mais que o MOV.

Antes da correção, a injeção sem limite de velocidade encheu a fila de áudio. Na repetição com velocidade limitada houve rejeição no índice 30, ao sair da proteção inicial de um segundo. O LT agora mantém a fila limitada a três quadros durante toda a tomada. O ensaio corrigido de 65 segundos durou 121 s no Mac, gravou 1.950 quadros em cada saída e preservou os tempos, mas falhou nas duas verificações de duração AAC. As trilhas terminaram em 64,996883 s, 3,12 ms antes do vídeo, acima da tolerância experimental de 1 ms.
