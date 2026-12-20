# Sincronismo e perda de quadros · 18/12/2026

**Escopo.** Testes locais com Swift 6.1.3 no WSL e FFmpeg 9.1 no Windows. Os MOVs têm padrões visuais e áudio sintético mono a 48 kHz. A geração sequencial por software não mede gravação simultânea, capacidade térmica ou desempenho em tempo real do iPhone. O alvo de produção, os codecs da câmera e os limites de proteção ficaram intactos.

## Controles de mídia

Cada imagem identifica o próprio instante. O leitor compara a identidade decodificada com o PTS e com o índice esperado. Isso identifica a troca do quadro 4 pelo 2 mesmo quando o arquivo mantém quantidade, duração e paridade. Os índices começam em zero. A versão Swift lê 16 faixas quadradas concêntricas na área comum dos recortes. No FFmpeg, duas linhas de barras complementares sinalizam também marcadores ilegíveis.

O sinal sonoro muda a cada quatro amostras. A cada quadro, o teste busca uma assinatura de 256 amostras por correlação, até 256 amostras para cada lado do centro esperado. Um valor positivo significa áudio atrasado. Correlação abaixo de 0,65 indica marcador ausente ou ambíguo. Desvio ou variação acima de 48 amostras (1 ms) reprova o ensaio sintético. Um desvio maior que a janela pode aparecer como marcador ausente. As posições medem os trechos marcados, sem garantir identidade bit a bit de todo o áudio.

[Resultados por caso e por saída](resultados-sincronismo.json) incluem contagem, PTS com erro, perdas, repetições, atrasos extremos em amostras, pico e cauda decodificada. Os arquivos temporários são descartados. O ensaio usa AAC a 96 kb/s. O campo `faults` descreve o defeito observado. Nos controles negativos, o teste exige encontrar o erro injetado no lado certo e aceitar o outro.

Os **21 cenários distintos** reúnem 9 pares de controle e 12 pares com defeito deliberado. A tabela resume os pares longos em resolução cheia, ambos em ProRes 422 LT a 30 FPS. As imagens de teste são padrões ampliados para a resolução de saída. Elas não medem detalhe óptico.

| Duração | Horizontal | Vertical | Quadros por arquivo | Amostras por arquivo | Perdas ou repetições | Desvio medido |
|---|---|---|---:|---:|---:|---:|
| 65 s | 3840 × 2160 | 1080 × 1920 | 1.950 | 3.120.000 | 0 | 0 amostras |
| 66 s | 1920 × 1080 | 2160 × 3840 | 1.980 | 3.168.000 | 0 | 0 amostras |

Os controles curtos cobrem os dois sentidos 4K/HD em LT por dois segundos cada. Em dimensões reduzidas foram testados LT a 30 FPS, H.264 a 60 FPS e a cadência mista H60 e V30. Neste último caso o leitor aceitou 120 quadros em H e 60 em V. Os pares LT de 65 e 66 s também passaram em dimensões reduzidas.

### Falhas deliberadas

- Troca 4→2, repetição dos dois quadros após o primeiro, ausência de 0 e 1, remoção do último quadro e lacuna no PTS do quadro 30.
- Adiantamento e atraso de 156 amostras, salto de 156 após um segundo, silêncio e saturação. O teste detectou cada caso sem marcar a saída de controle.
- Ao truncar os instantes simulados de pacotes a partir de 100 s, aparecem sobreposições e lacunas de uma amostra. Para simular um erro, o gerador descarta as sobreposições, concatena o áudio sem as lacunas e preenche o final com silêncio. Mesmo com duração correta, foram medidos adiantamentos de 150 amostras em 65 s (3,125 ms) e 156 em 66 s (3,25 ms). É uma explicação testável para diferenças históricas. Não há evidência de que o gravador tenha usado esse caminho.
- No controle de PCM, os pacotes de 1.600 quadros nos instantes 0, 1.599 e 3.200 somam 4.799 posições úteis. A última borda ainda indica 4.800. O ensaio do AudioPipeline com recorte real permanece pendente no SDK Apple.

## Picos após AAC

O ensaio aplicou o `VoiceFilter` do projeto ao sinal de 66 segundos, codificou com AAC do FFmpeg e decodificou em Float32. O pico de entrada é 0,25 vezes o ganho de teste. Ganho 4 chega a plena escala. Ganho 6 extrapola a faixa nominal de propósito. A proteção final ficou ativa nos dois modos. Todos os dez arquivos tiveram 3.168.000 quadros PCM e desvio medido de zero nas 1.980 janelas.

| Ganho | Pico antes do AAC, voz desligada | Pico após AAC | Amostras ≥ 1 em módulo | Pico após AAC, voz ligada | Amostras ≥ 1 em módulo |
|---:|---:|---:|---:|---:|---:|
| 1 | 0,2500 | 0,3695 | 0 | 0,5757 | 0 |
| 2 | 0,5000 | 0,7237 | 0 | 0,5928 | 0 |
| 3 | 0,6111 | 0,9635 | 0 | 0,7708 | 0 |
| 4 | 0,6429 | 1,1074 | 58 | 0,8331 | 0 |
| 6 | 0,6667 | 1,1920 | 891 | 0,8689 | 0 |

**Ponto de atenção.** O pico de 1,1074 com voz desligada ultrapassa a faixa nominal na saída em ponto flutuante. Uma conversão para PCM inteiro sem margem pode saturar. Ainda não foi medido o efeito no codificador Apple. Este resultado não demonstra distorção audível no iPhone. Repetir com o AAC nativo antes de ajustar o ganho.

## Reprodução local

Na raiz do AppCam-iOS, use Python com NumPy, FFmpeg e ffprobe disponíveis no PATH. A execução curta verifica 30, 60 e 60/30 FPS. Os argumentos extras são opcionais e combináveis. Os casos em resolução cheia podem levar vários minutos. A saída é uma linha JSON por par.

```sh
python Scripts/test-sync.py
python Scripts/test-sync.py --long --uhd --long-uhd
swift test
swift test -c release
```

Para repetir a medição de picos em um ambiente com Swift, XCTest e FFmpeg, use Bash. Esta sequência cria apenas dados sintéticos e mantém os arquivos na pasta temporária indicada. A execução local separou o Swift no WSL do FFmpeg no Windows, transportando o mesmo PCM binário. O comando de medição informa `over` independentemente do veredito de sincronismo.

```bash
set -euo pipefail
tmp="$(mktemp -d)"
echo "$tmp"
swiftc -O Core/VoiceFilter.swift Tests/CoreTests/SyncProbeTests.swift \
    Scripts/TestAudioLevels.swift -o "$tmp/levels"
for voice in off on; do
    for gain in 1 2 3 4 6; do
        echo "voice=$voice gain=$gain"
        "$tmp/levels" emit "$gain" "$voice" | ffmpeg -v error -y \
            -f f32le -ar 48000 -ac 1 -i pipe:0 -c:a aac -b:a 96k "$tmp/signal.m4a"
        ffmpeg -v error -i "$tmp/signal.m4a" -f f32le - | "$tmp/levels" measure
    done
done
```

## Verificações Swift e próximas execuções

Passaram **94 testes do núcleo** em Debug e Release. Com saídas simuladas, o teste usou StartupBuffer, PairWindow e ChannelPair do projeto. Interrompeu temporariamente a reserva de uma saída nos índices 0, 1, 29, 30 e no último quadro. A fila manteve os dois lados alinhados nas quatro combinações de duração e lado bloqueado. Em outro ensaio, o medidor Swift acertou 900 verificações de marcadores em PCM decodificado pelo FFmpeg, incluindo silêncio e deslocamentos.

A análise sintática com destinos iOS e macOS e a montagem do pacote passaram. O pacote temporário inclui VideoSampleTimes, TrialTrack e TrialResult extraídos de CameraTrial.swift sem copiar a interface iOS. O simulador exige 22 casos. Os verificadores receberam dez resultados simulados do simulador e onze da bancada macOS. Esses testes não substituem a compilação, a execução com Metal ou uma gravação no aparelho.

No Mac com Xcode e Metal, executar separadamente os casos curtos, as duas durações e a prova de pico. Os testes longos de gravação usam HD, cadência de mídia a 30 FPS e alimentação offline com espera entre imagens. As rajadas de cinco imagens verificam ProRes LT e HQ. O simulador cobre também pausa e retomada em cadência mista.

```sh
python3 Scripts/test-recorder.py
python3 Scripts/test-recorder.py --long
python3 Scripts/test-recorder.py --levels
bash Scripts/test-simulator.sh
```

No aparelho ainda faltam controle de temperatura, exposição e enquadramento real, relógios do sensor e microfone, perda no início, transição após um segundo, interrupções e fechamento. O ensaio de sincronismo físico requer um evento visível e audível comum.
