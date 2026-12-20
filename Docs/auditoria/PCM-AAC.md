# Áudio original e exportação verificada

## Decisão

Gravar PCM nas duas pistas MOV à taxa do microfone. Conservar a precisão da entrada e só aplicar o realce de voz quando escolhido. Manter a exportação original para Fotos e o compartilhamento original disponíveis. Oferecer o AAC como cópia explícita na revisão, porque duplicar o vídeo 4K pode consumir dezenas de GB. Fazer leitura em blocos fora da fila de captura, medir o pico estimado entre amostras e escolher um ganho constante comum aos canais. Codificar apenas uma pista AAC para um par com o mesmo som, verificar após decodificação e reutilizar por passthrough. Se as pistas divergirem, o espaço for insuficiente ou a verificação falhar, preservar as fontes e recusar a cópia.

Um corte de ganho fixo prejudicaria as gravações baixas. Um limitador em tempo real alteraria a dinâmica. A [comparação anterior](AUDIO-LONGO.md) orienta a escolha. O AAC continua com perdas. A gravação em PCM não restaura saturação anterior ao aplicativo.

## Implementação local

- `App/Recording/AudioPipeline.swift` mantém a taxa e a profundidade da fonte PCM em cada MOV. `PairRecorder` entrega o mesmo pacote aos dois escritores. O modo padrão não passa pelo limitador. O realce de voz altera o sinal quando ligado. Um formato incompatível gera erro antes de iniciar os dois vídeos.
- Na revisão, escolher **Partilhar → AAC com picos verificados → Enviar**. A alternativa **Manter som original** continua disponível, inclusive para gravações antigas em AAC. **Salvar** e a importação automática em Fotos mantêm o fluxo original. O vídeo combinado tem sua própria exportação.
- `Core/AudioHeadroom.swift` estima picos em quatro fases com um filtro de 12 coeficientes por fase. Mantém o histórico entre blocos. O ganho parte de uma meta de −1,2 dB e nunca aumenta o volume. Se a cópia decodificada ultrapassar −1 dB, o próximo ganho mira −1,4 dB com base no excesso. Até quatro tentativas, sempre a partir do PCM.
- `App/Recording/VerifiedAudioExport.swift` compara tempos e SHA-256 do PCM decodificado dos dois vídeos. Solicita até 160 kb/s por canal, decodifica o AAC e confere duração e pico. Usa [AVAssetExportPresetPassthrough da Apple](https://developer.apple.com/documentation/avfoundation/avassetexportpresetpassthrough) para inserir a mesma faixa em cada cópia. Confere o tempo de vídeo e o hash das amostras decodificadas após a montagem. As cópias só ficam disponíveis depois da verificação do par. Falhas descartam a pasta temporária daquela tentativa.
- O espaço de gravação é estimado conservadoramente para duas pistas de até 192 kHz, estéreo e 32 bits. Em 48 kHz mono Float32, são 1,3824 GB de áudio por hora somando os dois arquivos. Em estéreo Float32 são 2,7648 GB. A exportação também reserva espaço para cópias dos vídeos.

## Testes de 30 e 60 minutos

Pares gerados por software em Windows, em sequência, com padrões de 160×90 e 90×160 e PCM Float32 mono a 48 kHz. A resolução reduzida permite testar a linha do tempo de uma hora com todos os quadros. O padrão de 18 bits identifica cada quadro individualmente. As correlações usam uma assinatura de áudio por imagem e medem o atraso em amostras.

| Duração | Codec e FPS H/V | Quadros H/V | Amostras por pista | Perdas / repetições | Atraso mín.–máx. |
|---|---|---:|---:|---:|---:|
| 30 min | ProRes 422 LT 30/30 | 54.000 / 54.000 | 86.400.000 | 0 / 0 | 0–0 |
| 60 min | H.264 60/30 | 216.000 / 108.000 | 172.800.000 | 0 / 0 | 0–0 |

Nos [pares MOV](duracao-30-60.json), os hashes das duas faixas PCM coincidiram com a fonte de cada ensaio. As cópias tinham o mesmo AAC e os pacotes de vídeo de cada original. Foram 432.000 imagens verificadas. Não houve falha de PTS, marcadores fracos ou amostras no limite nas entregas. O controle independente com reamostragem FFmpeg a 192 kHz precisou de duas passagens em ambos os ensaios. Os picos estimados caíram de −0,437 para −1,363 dB e de −0,260 para −1,385 dB, respectivamente.

## Verificação do código Swift

Repetimos o mesmo sinal em um [ensaio de áudio separado](swift-aac-30-60.json) com o medidor e a política de ganho reais de `Core/AudioHeadroom.swift`, compilados em Swift 6.1.3 no WSL. O FFmpeg 9.1 executou a codificação e decodificação AAC mono a 160 kb/s. O campo `gainDB` de uma tentativa recusada indica o ganho para a próxima codificação. O primeiro registro de cada série corresponde à fonte.

| Duração | Pico Swift inicial do AAC | Ganho final | Pico final Swift | Mesmo AAC final medido por FFmpeg a 192 kHz |
|---|---:|---:|---:|---:|
| 30 min | −0,270 dB | −4,594 dB | −1,441 dB | −1,151 dB |
| 60 min | −0,179 dB | −4,686 dB | −1,470 dB | −1,261 dB |

As duas cópias passaram na segunda tentativa e ficaram abaixo de −1 dB nos dois medidores. As diferenças entre interpoladores chegam a 0,29 dB nestas cópias. A medição é experimental, sem certificação de pico verdadeiro. O ganho pode reduzir o volume do trecho inteiro. Não houve escuta de voz real.

Os 101 testes Swift passaram em Debug e Release. Incluem estéreo, transições entre blocos, descarte de preenchimento do AAC, lacunas, sobreposições e rejeição após quatro tentativas. O manifesto da bancada nativa com 18 fontes e dois arquivos de teste foi validado. O Swift analisou a sintaxe do app. Ainda falta compilar com o SDK Apple e executar o teste que grava PCM, exporta e relê as duas cópias em AVFoundation.

### Repetição

Com Python, NumPy, FFmpeg e Swift no mesmo ambiente, executar na raiz do projeto.

```bash
swift test
swift test -c release
python3 Scripts/test-sync.py --long
python3 Scripts/test-endurance.py
tmp="$(mktemp -d)"
swiftc -O Core/AudioHeadroom.swift Scripts/TestAudioHeadroom.swift -o "$tmp/meter"
python3 Scripts/test-swift-aac.py --meter "$tmp/meter"
python3 Scripts/test-recorder.py --prepare-only
```

No Mac, executar `python3 Scripts/test-recorder.py --levels` e `bash Scripts/test-simulator.sh`. No iPhone, verificar o áudio do microfone com e sem realce, o suporte do codificador à taxa solicitada, alinhamento após pausa, cortes, cancelamento e espaço insuficiente. Confirmar reprodução em Fotos, compartilhamento e duração real em 4K. Os ensaios offline não medem pressão térmica, largura de banda sustentada ou consumo de bateria.

### Complemento em resolução completa

[ProRes 422 LT em 4K e 1080p por 30 e 60 minutos](PRORES-LT-4K-30-60.md) registra os novos pares de 30 FPS com a mesma referência de áudio. O ensaio de uma hora foi executado por inteiro no SSD depois de interromper uma tentativa no disco USB.

## Alinhamento e cancelamento · 19/12/2026

A verificação anterior admitia até uma amostra de diferença temporal e podia aceitar um deslocamento de conteúdo com duração preservada. A revisão local passou a conferir o início, a duração e o fim na escala do microfone, com tolerância inferior a meia amostra. Confere também a diferença entre áudio e vídeo nas duas pontas antes e depois da montagem.

A comparação do AAC com o PCM guarda até três janelas de 2.560 amostras por canal, no começo, meio e fim. Em cada janela procura um trecho de 512 amostras com deslocamento de até 1.024 amostras para cada lado. A exportação recusa deslocamentos claros. Silêncio, trechos muito curtos ou correlações ambíguas não demonstram alinhamento. Defeitos entre janelas ou fora do intervalo podem passar despercebidos. As verificações de duração, continuidade e integridade continuam obrigatórias.

**Resultados locais.** [Dados medidos por caso](alinhamento-aac.json). O medidor Swift examinou AAC do FFmpeg em 44,1 e 48 kHz, mono e estéreo. Os quatro controles limpos não geraram alerta. Identificou os 24 deslocamentos inseridos após a decodificação, inclusive ±1 e ±1.024 amostras e diferenças restritas ao meio ou fim de um canal. No JSON, `null` significa que não foi identificado um deslocamento claro. Os 106 testes Swift passaram em Debug e Release. Um novo par sintético de 10 s em ProRes LT, 4K e 1080p a 30 FPS, passou com 300 imagens por lado e desvio de zero amostras nos marcadores.

**Temporários.** A bancada encerra ambos os processos de codificação antes da limpeza. Três testes simularam interrupção, erro do segundo codificador e falha ao iniciá-lo. Os temporários foram removidos e o arquivo de controle preexistente foi preservado. A pasta antiga dos testes longos foi removida após conferir os resultados salvos, liberando 13,18 GB.

No app, os cortes intermediários do AAC usam uma pasta própria descartada ao sair da operação. A exportação observa o cancelamento durante as etapas de leitura e cópia. O teste nativo inclui uma segunda entrada ilegível e uma tarefa já cancelada. Apenas a sintaxe e o manifesto foram verificados aqui. Faltam o SDK Apple e testes reais de cancelamento durante a cópia, cortes com origem diferente de zero e reprodução das entregas.

```bash
swiftc -O Core/AudioHeadroom.swift Scripts/TestAudioHeadroom.swift -o "$tmp/meter"
python3 Scripts/test-aac-alignment.py --meter "$tmp/meter"
python3 Scripts/test-uhd-cleanup.py -v
python3 Scripts/test-uhd-endurance.py --seconds 10 --controls --gpu NVIDIA
```

Usar a pasta temporária definida acima. Sem Vulkan, omitir `--gpu NVIDIA`.
