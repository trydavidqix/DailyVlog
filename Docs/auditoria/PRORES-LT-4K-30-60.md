# ProRes 422 LT em 4K e 1080p · 19/12/2026

## Resultado

| Duração | H 3840×2160 | V 1080×1920 | Perdidos / repetidos | Atraso PCM e AAC |
|---|---:|---:|---:|---:|
| 30 min | 54.000 quadros | 54.000 quadros | 0 / 0 | 0 amostras |
| 60 min | 108.000 quadros | 108.000 quadros | 0 / 0 | 0 amostras |

Nos quatro arquivos, a sequência começou em 0, 1, 2 e terminou em 53.999 ou 107.999. Foram 324.000 quadros, todos em ordem. Não houve falha de tempo, repetição, lacuna ou marcador de áudio inconclusivo. Cada pista teve exatamente 86.400.000 ou 172.800.000 amostras.

A coluna de atraso registra a diferença entre o áudio e o marcador previsto em cada quadro. A leitura inclui os primeiros quadros, todos os intermediários e os últimos de cada vídeo. H e V indicam horizontal e vertical. [Medições por arquivo, tempos e hashes](prores-lt-4k-30-60.json).

## Áudio

Os dois arquivos de cada par preservaram as amostras do sinal original PCM Float32 mono a 48 kHz. A fonte inclui pulsos de amplitude máxima de propósito. O sinal de 30 minutos tem 67.404 amostras exatamente no limite e o de uma hora tem 135.756. Nenhuma ultrapassou esse limite nas amostras do PCM. Na interpolação a 192 kHz, o pico estimado da fonte alcançou +2,61 dB. Portanto, preservar o original pode deixar picos entre amostras acima do limite de reprodução.

| Duração | Pico do primeiro AAC | Ganho final aplicado à fonte | Pico do AAC aceito |
|---|---:|---:|---:|
| 30 min | −0,437 dB | −4,772 dB | −1,363 dB |
| 60 min | −0,260 dB | −4,949 dB | −1,385 dB |

O FFmpeg codificou a 160 kb/s e mediu novamente após decodificar. O ganho constante reduz também os trechos baixos. A primeira tentativa foi rejeitada pelo critério de −1 dB e a segunda foi feita diretamente do PCM. O mesmo AAC foi inserido nas duas cópias de cada par. A medição de picos é uma estimativa de bancada.

## Método e alcance

- Windows, FFmpeg 9.1 e PyAV 19.1.0. Dois processos em paralelo por duração, horizontal 3840×2160 em `prores_ks_vulkan` e vertical 1080×1920 em `prores_aw`. Ambas as saídas são ProRes 422 LT, `apcs`, 10 bits, 30 FPS.
- O ensaio ampliou um padrão sintético de 20×2 células para cada resolução antes da codificação. O padrão comprime muito mais que cenas de câmera. Os tamanhos dos arquivos não servem para estimar espaço ou desempenho no iPhone.
- Conferência dos tempos de apresentação e duração dos pacotes de áudio e vídeo. Comparação dos hashes de PCM com a fonte, de AAC com a faixa verificada e de vídeo antes e depois da exportação. Decodificação integral da imagem das cópias, leitura do código de 18 bits e correlação de áudio em cada posição esperada no original e na cópia.
- Em controles de 10 s, a substituição dos quadros 0 e 1 pelo quadro 2 foi detectada mesmo mantendo a quantidade de imagens. Atrasar o áudio em uma amostra também foi detectado.
- A verificação de 30 minutos usou cópias temporárias no SSD, confirmadas pelo SHA-256 do MOV completo. A primeira tentativa de uma hora foi interrompida porque o disco USB deixou de acompanhar as gravações. O ensaio válido foi reiniciado por inteiro no SSD, sem concatenar trechos.

O teste cobre os arquivos gerados em resolução completa e o procedimento de exportação com FFmpeg. O microfone, os codificadores da Apple, a velocidade sustentada em 4K, o aquecimento e a captura simultânea no AppCam ainda precisam de ensaio no dispositivo.

## Repetir

Na raiz de AppCam-iOS, use um volume temporário rápido com pelo menos 73 GB livres para o teste de uma hora. Python 3.11+, NumPy, PyAV, FFmpeg e ffprobe devem estar disponíveis.

```powershell
python Scripts/test-uhd-endurance.py --gpu NVIDIA --seconds 10 --controls
python Scripts/test-uhd-endurance.py --gpu NVIDIA --seconds 1800 3600
```

Sem Vulkan, omita `--gpu NVIDIA` para usar a CPU nos dois vídeos. O script imprime o JSON ao terminar e remove as mídias sintéticas temporárias.
