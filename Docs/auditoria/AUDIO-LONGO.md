# Picos de áudio e gravações longas · 18/12/2026

> Atualização de 19/12/2026. A [implementação local e os testes de 30 e 60 minutos](PCM-AAC.md) substituem a descrição do gravador abaixo. Este relatório registra a comparação que guiou a mudança.

**Recomendação para avaliar no AppCam.** Preservar áudio sem perdas durante a captura, com os mesmos tempos nos dois MOVs. Para exportar em AAC, ajustar o nível uma vez por tomada, medir a cópia decodificada e repetir a partir do áudio original se faltar margem. Reaproveitar o mesmo AAC em H e V, copiando o vídeo sem recodificação. Manter as duas gravações independentes e disponíveis mesmo se a exportação falhar.

O protótipo funciona na bancada com sinais sintéticos. Não foi integrado ao aplicativo. A gravação atual usa proteção de picos em `Core/VoiceFilter.swift` e AAC de até 96 kb/s por canal em `App/Recording/AudioPipeline.swift`. O fluxo proposto tem custo extra de espaço e processamento após a gravação.

## Evidências

- 128 combinações de sinal, processamento e codec. Foram 5 sinais × 8 métodos × 3 codecs e mais 8 controles de 180 s com volume variável. O ensaio de 66 s reproduziu as 58 amostras no limite ou acima com o filtro Swift atual e o AAC do FFmpeg a 96 kb/s.
- A variante `verified` ficou abaixo de −1 dB estimado nas 11 combinações AAC, sem amostras no limite. Cinco precisaram de nova passagem. No controle baixo o ganho permaneceu em 0 dB. No controle estéreo o ganho foi comum aos dois canais.
- No sinal variável de 180 s, o primeiro AAC a 160 kb/s atingiu −0,554 dB. A segunda tentativa ficou em −1,312 dB, com variação RMS de −4,696 dB sobre a fonte. Os 5.400 marcadores tiveram atraso medido de zero amostras. As duas saídas H.264 de resolução reduzida, 10.800 e 5.400 imagens, receberam o mesmo AAC. Os hashes dos pacotes de vídeo coincidiram com os de cada original. Os hashes do PCM decodificado coincidiram entre H e V.
- Em quatro MOVs de 5 minutos, PCM de 24 bits e ALAC de 24 bits recuperaram exatamente os 14.400.000 quadros estéreo da fonte de 16 bits em cada arquivo. O teste reservou dois bits para margem, reduzindo a amplitude a um quarto e aplicando a operação inversa na comparação. A reprodução sem compensação fica 12,04 dB mais baixa. Esse ajuste foi um controle de reversibilidade. Ele não é uma recomendação de volume e não demonstra reversibilidade para uma entrada Float32 arbitrária.

### Comparação no sinal de estresse de 66 s

| Método | Codec por canal | Pico estimado após decodificação | Amostras ≥ 1 em módulo | Variação RMS | SI-SDR |
|---|---|---:|---:|---:|---:|
| Atual | AAC 96 kb/s | 1,18 dB | 58 | -1,94 dB | 11,10 dB |
| Atual | AAC 160 kb/s | 0,13 dB | 0 | -1,85 dB | 14,51 dB |
| Atual −3 dB | AAC 160 kb/s | -2,65 dB | 0 | -4,85 dB | 14,48 dB |
| Linear 0,5 | AAC 160 kb/s | -2,70 dB | 0 | -6,11 dB | 18,94 dB |
| Limitador 0,5 | AAC 160 kb/s | -2,52 dB | 0 | -5,83 dB | 18,82 dB |
| Ganho verificado | AAC 160 kb/s | -1,59 dB | 0 | -4,93 dB | 18,96 dB |

SI-SDR compara a forma de onda com a referência depois de compensar o ganho global. Maior é melhor neste ensaio. Valores extremos em sinais proporcionais são condicionados pela precisão numérica. A métrica não mede preferência auditiva. Os sinais são ruído determinístico, harmônicos modulados, um tom de 997 Hz, transientes estéreo e um padrão com picos entre amostras. Não houve avaliação perceptiva de voz real.

A redução fixa de 3 dB também reduziu os trechos baixos em 3 dB. O limitador de canais vinculados preservou os trechos baixos isolados, mas mudou a dinâmica do sinal variável. Neste último, a 160 kb/s, o SI-SDR foi 11,64 dB com o limitador, 14,70 dB com o filtro atual e 18,92 dB com o ganho único verificado. O ganho único exige conhecer a gravação inteira. Um único pico alto pode baixar o volume do restante.

### Como interpretar e repetir

A [Apple](https://www.apple.com/apple-music/apple-digital-masters/docs/apple-digital-masters.pdf) recomenda margem e verificação do áudio codificado. A [ITU-R BS.1770-5, anexo 2](https://www.itu.int/dms_pubrec/itu-r/rec/bs/R-REC-BS.1770-5-202311-I%21%21PDF-E.pdf#page=20) descreve picos entre amostras. Usamos reamostragem de 48 para 192 kHz em ponto flutuante com FFmpeg e o maior valor entre o pico original e o reamostrado. É uma estimativa experimental. A meta escolhida de −1 dB após decodificação não certifica conformidade ou ausência de distorção audível. Nenhum processamento posterior recupera informação já saturada na entrada.

O método verificado começa com limite estimado de −1,2 dB e nunca amplifica. Se o pico decodificado superar −1 dB, refaz a cópia a partir da fonte, mirando −1,4 dB com base no excesso medido. Limite de quatro tentativas. Um substituto que sempre excedia o limite foi rejeitado. Os demais controles usam filtro atual, filtro com −3 dB, ganho linear 0,5, limitadores vinculados com tetos 0,5 e 0,45, variante para transientes e ganho único com meta de −3,5 dB.

## Ensaios de duração

| Duração | Saída horizontal | Saída vertical | Quadros H / V | Perdas / repetições | Desvio nos marcadores |
|---|---|---|---:|---:|---:|
| 120 s | LT 3840×2160 30 FPS | 1080×1920 30 FPS | 3600 / 3600 | 0 / 0 | 0 amostras |
| 120 s | LT 1920×1080 30 FPS | 1080×1920 30 FPS | 3600 / 3600 | 0 / 0 | 0 amostras |
| 600 s | H.264 320×180 60 FPS | 180×320 30 FPS | 36000 / 18000 | 0 / 0 | 0 amostras |
| 300 s | LT 320×180 30 FPS | 180×320 30 FPS | 9000 / 9000 | 0 / 0 | 0 amostras |

Os testes geram arquivos sequencialmente por software. O padrão de imagem é ampliado para as dimensões de saída. As medidas validam os arquivos e a detecção de falhas. Não medem resolução óptica, gravação em tempo real, consumo ou limite térmico do iPhone. Os identificadores passaram de 12 para 16 bits na bancada Python. A troca deliberada do quadro 4.096 pelo primeiro foi detectada apenas em V. Em Swift, 95 testes passaram em Debug e Release, incluindo 10 minutos com saídas simuladas, bloqueios a cada minuto e falhas injetadas de cadência mista.

### Comandos

Na raiz de AppCam-iOS, com Swift, XCTest, Python, NumPy e FFmpeg disponíveis. As execuções locais usaram Swift 6.1.3 no WSL e FFmpeg 9.1 no Windows, ligados por PCM binário. O exemplo abaixo usa uma só máquina com as ferramentas no PATH.

```bash
tmp="$(mktemp -d)"
swiftc -O Core/VoiceFilter.swift Tests/CoreTests/SyncProbeTests.swift \
    Scripts/TestAudioLevels.swift -o "$tmp/levels"
python3 Scripts/test-audio-peaks.py --levels "$tmp/levels"
python3 Scripts/test-audio-peaks.py --levels "$tmp/levels" --endurance
python3 Scripts/test-audio-master.py
python3 Scripts/test-sync.py --endurance --hd-pair --uhd-pair
swift test
swift test -c release
```

[Dados medidos por caso](resultados-audio-longo.json). No Mac, comparar com `python3 Scripts/test-recorder.py --levels` antes de mudar a captura. Confirmar suporte a PCM ou ALAC nos dois escritores, leitura em Fotos e editores, formatos reais do microfone, precisão, taxa de áudio, espaço livre e sincronismo após pausa. Para PCM estéreo de 24 bits a 48 kHz, duas cópias somam 34,56 MB por minuto de áudio, contra 2,88 MB por minuto de AAC estéreo a 96 kb/s por canal, sem contar contêiner ou vídeo. AAC é uma entrega com perdas mesmo quando a margem está correta.
