# Pausa e retomada em ProRes 422 LT

## Ensaio de 19/12/2026

O par tem um vídeo horizontal de 3840×2160 e um vertical de 1080×1920, ambos em ProRes 422 LT, 10 bits, 30 FPS. O sinal de microfone é sintético, PCM Float32 mono a 48 kHz. A duração útil exclui as pausas. O relógio de entrada continua avançando durante cada intervalo excluído.

| Tempo útil | Pausas | Tempo excluído | Quadros H / V | Amostras por pista | Pico AAC estimado |
|---|---:|---:|---:|---:|---:|
| 30 min | 15 | 2.096 quadros · 69,867 s | 54.000 / 54.000 | 86.400.000 | −1,633 dB |
| 60 min | 25 | 3.838 quadros · 127,933 s | 108.000 / 108.000 | 172.800.000 | −1,555 dB |

[Resultados por faixa e por retomada](pausas-30-60.json). A leitura de 324.000 imagens encontrou zero perdas inesperadas, repetições ou inversões. Nos dois pares, os marcadores de áudio tiveram deslocamento de zero amostras nas pistas originais e AAC, inclusive antes e depois das 40 pausas. O sinal de teste exigiu duas passagens por duração. Em ambas, a primeira medição de −0,078 dB excedeu a meta. A segunda passou com ganho de −5,131 dB aplicado ao PCM original.

Os índices brutos avançaram de 0 a 56.095 no teste de 30 minutos e de 0 a 111.837 no de 60 minutos. O recorte precisou separar 32 e 52 bordas de pacote, respectivamente. Nenhum dado das pausas foi incluído no PCM útil conforme a comparação independente abaixo.

## O que foi medido

1. A simulação gera a fonte sonora completa, incluindo o conteúdo que será descartado. A origem do relógio é a amostra 4.800.012. Cada quadro ocupa 1.600 amostras e o microfone entrega pacotes de 1.024. Para cada trecho ativo, a bancada corta os pacotes nas duas bordas e compensa o intervalo omitido a partir do primeiro quadro retomado.
2. As pausas variam de 1 a 900 quadros de entrada, ou 33,33 ms a 30 s. Há cortes depois do primeiro quadro, perto do primeiro segundo, ao longo da gravação, no meio e antes dos três últimos quadros. Uma referência separada calcula os índices esperados no relógio original e o SHA-256 do PCM útil sem passar pelo recorte em pacotes.
3. Dois processos FFmpeg em paralelo geram os MOVs no SSD temporário. Os dois recebem o mesmo PCM. Uma cópia com AAC a 160 kb/s por canal é gerada a partir do PCM com ganho constante e verificação do pico decodificado a 192 kHz. A estimativa de pico entre amostras tem meta de −1 dB. O sinal de entrada inclui picos de plena escala deliberados.
4. A análise percorre os tempos de cada pacote, compara as trilhas PCM com a referência e verifica o mesmo AAC nas duas cópias. O SHA-256 dos pacotes de vídeo deve coincidir entre cada original e sua cópia. Cada imagem da cópia é decodificada e identificada por 18 bits mais marca de controle, preservando a numeração bruta da câmera. Os únicos saltos permitidos são os da programação de pausas.
5. Cada faixa PCM e AAC é decodificada. Em cada quadro, a correlação procura uma assinatura de 256 amostras com deslocamento de até ±256 amostras. Marcadores fracos reprovam o teste. O JSON registra os tempos, índices brutos e deslocamentos imediatamente antes e depois de cada pausa. Os índices começam em zero.

## Comparação independente do PCM

A execução longa começou antes da inclusão de `reference_hash` no script. O comando de conferência foi executado separadamente no Windows, uma vez após o primeiro par e novamente após o segundo. Os valores foram acrescentados ao JSON em `reference.expected_sha256`. Para cada período, esse valor coincidiu com `reference.pcm_sha256` e com `master.audio_sha256` de H e V. A referência usa o mesmo sinal sintético determinístico, mas seleciona as amostras diretamente a partir da sequência de quadros esperada, sem o recorte de pacotes nem a subtração de tempo da montagem.

| Tempo útil | SHA-256 do PCM esperado e observado |
|---|---|
| 30 min | `d339c60bc07920175f905ebcf2296f5ed9b905b738ff6d0c517e06fe414c71ed` |
| 60 min | `cf51801b51e9d9bca56d5adad2a2af4602c759ca0f713a5736bc283f141b8530` |

Para reproduzir apenas a comparação, sem criar novas mídias, executar com Python na raiz do projeto.

```python
import json, runpy
from pathlib import Path
bench = runpy.run_path("Scripts/test-pause-endurance.py")
rows = json.loads(Path("Docs/auditoria/pausas-30-60.json").read_bytes())["checks"]
for row in rows:
    n = 30 * row["seconds"]
    expected = bench["reference_hash"](bench["oracle"](n, bench["schedule"](n)))
    assert expected == row["reference"]["pcm_sha256"]
    assert all(row[side]["master"]["audio_sha256"] == expected for side in ("H", "V"))
```

## Controles de falha

Em uma execução separada de `python Scripts/test-pause-endurance.py --gpu NVIDIA --seconds 10 --controls`, os resultados da função `controls` foram registrados no campo `controls` do JSON. Em cópias descartáveis de 10 s, a bancada substituiu o primeiro quadro da segunda retomada pelo anterior. Detectou uma repetição e a ausência do índice bruto 45 na posição útil 29. Também detectou avanço e atraso de uma amostra limitados ao áudio dessa mesma posição. Na versão limpa, o par de 10 s com cinco retomadas passou nas verificações.

## Escopo e reprodução

Windows, Python 3.13, NumPy, FFmpeg 9.1 e PyAV 19.1.0. O processamento foi offline. As pausas foram simuladas no fluxo de entrada antes da codificação contínua dos dois arquivos. Não houve acionamento de controles físicos, execução de `PairRecorder`, medição de temperatura nem observação de filas do iPhone. O padrão de marcadores ocupa as dimensões completas, mas é mais compressível que uma cena real. Não há escuta de fala, e ausência de desvio nos marcadores não exclui um clique audível no corte.

Na raiz do projeto, usar um SSD temporário com pelo menos 73 GB livres. O comando recusa um destino de relatório já existente. Usar outro nome ao repetir.

```powershell
python Scripts/test-pause-endurance.py --gpu NVIDIA --controls --report Docs/auditoria/pausas-repeticao.json
```

Omitir `--gpu NVIDIA` para usar CPU nos dois lados. Para uma verificação curta, acrescentar `--seconds 10`. Cada par grava seu resultado depois da remoção das mídias temporárias. Os controles curtos da execução registrada foram executados separadamente. No Mac e no iPhone, repetir com os controles reais de pausa e retomada, incluindo uma parada ainda em pausa e a troca de rota de áudio, conferindo novamente PCM, AAC, tempos e imagens.
