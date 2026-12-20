# Calibração pessoal do Daily Vlog no iPhone 16 Pro

## Calibração 1080p no app

Disponível no [build 17](../BUILD-17.md), instalado no iPhone em 20/12/2026. As medições físicas continuam pendentes.

1. Em Vídeo, toque no botão de formato no alto (por exemplo, **HD 30**) e escolha **Calibrar 1080p · 30 e 60 FPS**. A câmera normal fica suspensa até voltar.
2. Comece com **Ambos os modos**, **30 e 60**, **Alta**, **1 min**. São quatro tomadas automáticas, mais o tempo para preparar a câmera e ler os arquivos. A principal grava horizontal e vertical. Com traseira e frontal, escolha entre 16:9 e 9:16 para cada uma.
3. Mantenha a orientação do iPhone, movimente a cena e fale. Selecione **Iniciar calibração**. Para interromper, use **Parar calibração**. Ir ao fundo também cancela. Uma pausa opcional de um segundo ocorre no meio de cada tomada.
4. Abra cada resultado. Para avaliar o uso real, escolha só o perfil desejado e repita por 5, 15, 30 ou 60 minutos conforme o espaço. Compare Alta com Normal em rodadas distintas. Uma vitória em 1 min vale apenas para 1 min.

| Ordem padrão | Câmeras | Arquivos | FPS de cada vídeo |
|---|---|---|---|
| 1 | Principal traseira | Horizontal e vertical | 30 |
| 2 | Traseira e frontal | Um por câmera | 30 |
| 3 | Principal traseira | Horizontal e vertical | 60 |
| 4 | Traseira e frontal | Um por câmera | 60 |

O teste usa o caminho normal de vídeo HD SDR H.264, estabilização solicitada, zoom inicial de 1× e áudio PCM. Alta tem alvo de 16,2 Mb/s por vídeo em 30 FPS e 29,7 Mb/s em 60 FPS. Normal usa 12 e 22 Mb/s. Uma fonte maior pode alimentar os dois recortes. O histórico sinaliza ampliação. A resolução do arquivo, sozinha, não comprova detalhe nativo.

### Critérios automáticos

- Confirmar rota, perfil, dimensões, codec e duração. Exigir FPS dentro de 0,5% da meta, contagens iguais, tempos crescentes, sem perdas reportadas nem intervalos de 1,5 quadro ou mais. Comparar todos os tempos de apresentação entre arquivos, com desvio máximo de um quadro.
- Conferir o início e o fim de cada pista com tolerância de um quadro. Exigir PCM contínuo e idêntico, sinal presente e pico estimado abaixo de 0 dBTP. Os dados de áudio e os hashes não entram no relatório.
- Exigir pressão da câmera e estado térmico abaixo de sério. Em MultiCam, verificar os dois custos até 1. Um perfil reduzido, ausente, cancelado ou incompleto não recebe aprovação. O teste termina ao detectar pressão alta. O app de uso normal conserva as próprias proteções.
- Exigir duas rodadas distintas e consecutivas daquele perfil em condições equivalentes para sugeri-lo. Registrar build, iOS, alimentação, duração, pausa, câmera, rotação, formato de entrada, microfone e estabilização. Para a seleção atual, priorizar ausência de ampliação, menor pressão e depois FPS. Nenhuma preferência é aplicada automaticamente.

O [coordenador](../../App/Diagnostics/CameraTrial.swift) verifica a bateria e o espaço antes de cada tomada. Os pares ficam em diretório temporário exclusivo, sem exportação para Fotos. A [tela de calibração](../../App/Diagnostics/CalibrationScreen.swift) armazena as últimas 160 medições em `Application Support/DailyVlog-HD-v1.json`. O progresso fica em `Caches/DailyVlog-HD-current.json`. A [lógica de avaliação](../../Core/HDCalibration.swift) não usa os ensaios antigos para sugerir configurações.

A inspeção por tempo não identifica imagens visualmente repetidas com tempos diferentes. Para confirmar nitidez, fluidez da tela, distorção já presente na entrada e sincronismo labial, faça uma tomada normal com os mesmos ajustes e siga o protocolo abaixo.

## Coleta no aparelho

1. Usar a versão de uso normal. Registrar build, iOS, lentes, orientação de cada saída, formato do sensor, região recortada, estabilização, zoom, áudio, brilho, capa, carga, espaço e ambiente. Separar bateria de carregador.
2. Com Modo de Desenvolvedor ativo, abrir Ajustes → Desenvolvedor → Performance Trace. Escolher Power Profiler e marcar o app se disponível. Adicionar Performance Trace à Central de Controle, iniciar antes da tomada e encerrar depois. Analisar no Mac em Instruments. A [Apple](https://developer.apple.com/documentation/xcode/measuring-your-app-s-power-use-with-power-profiler) explica que o consumo geral aparece zerado durante a carga. Confirmar também uma rodada sem instrumentação.
3. Começar com 1 e 5 min. Avançar para 15, 30 e 60 min só nos perfis viáveis. Partir de estado térmico nominal para comparar perfis. Repetir o favorito após uso normal, incluindo caminhada, foco perto/longe, mudança de luz, zoom e fala. Separar tomada contínua de pausa e retomada.
4. Fazer uma palma visível e audível no início, meio, fim e após cada retomada. Em câmeras opostas, repetir a marca de cada lado. Conferir em cada arquivo o quadro do contato e o pico sonoro. Comparar também o mesmo áudio entre arquivos. Se a marca não estiver visível, deixar sincronismo perceptivo pendente.

## O que medir

- **Câmeras.** Em MultiCam, rejeitar custo de hardware acima de 1 e descartar para uso prolongado custo de pressão acima de 1. Monitorar a pressão de cada sensor e o estado térmico do iOS. Com uma saída de câmera e dois gravadores, [hardwareCost](https://developer.apple.com/documentation/avfoundation/avcapturesession/hardwarecost) pode ser zero. Ver [WWDC26](https://developer.apple.com/videos/play/wwdc2026/303/?time=1108) e [systemPressureCost](https://developer.apple.com/documentation/avfoundation/avcapturemulticamsession/systempressurecost).
- **Gravação e tela.** Cruzar [motivos de descarte](https://developer.apple.com/documentation/avfoundation/avcapturevideodataoutputsamplebufferdelegate/captureoutput%28_%3Adiddrop%3Afrom%3A%29), filas, GPU, gravação e mudanças de perfil com os tempos de apresentação nos dois arquivos. Investigar congelamentos da prévia e dos controles com [Animation Hitches e Hangs](https://developer.apple.com/documentation/xcode/improving-app-responsiveness). Inspecionar movimento, nitidez, exposição e estabilização visualmente.
- **ProRes.** No iOS 27, avaliar [AVProVideoStorage](https://developer.apple.com/documentation/avfoundation/avprovideostorage) para reduzir variações de escrita. Verificar suporte global, capacidade, ocupação e [suporte de cada gravador](https://developer.apple.com/documentation/avfoundation/avassetwriter/isprovideostoragesupported) antes de iniciar. Validar o par simultâneo em ensaio separado. O benefício térmico é desconhecido.

## Conferência no Windows

Em cópias locais dos dois originais, repetir por arquivo. Os comandos leem a mídia sem alterá-la. Referências de [ffprobe](https://ffmpeg.org/ffprobe.html) e [FFmpeg](https://ffmpeg.org/ffmpeg-filters.html#ebur128-1).

```powershell
ffprobe -v error -show_streams -show_format -of json "A.mov"
ffprobe -v error -select_streams v:0 -show_frames -show_entries frame=best_effort_timestamp_time -of csv=p=0 "A.mov"
ffmpeg -hide_banner -nostats -i "A.mov" -map 0:a:0 -af "ebur128=peak=true:framelog=verbose" -f null -
```

Comparar os intervalos com a cadência efetiva, inclusive os primeiros quadros. Procurar repetições em cenas em movimento. Verificar cortes, saturação e distorção na fala, inclusive na exportação AAC. Picos isolados e durações iguais não comprovam qualidade nem sincronismo.

## Conferência visual complementar

Marcar **validado por X minutos** após duas tomadas na duração escolhida com os dois arquivos íntegros, perfil mantido, zero perdas ou repetições indevidas, sem congelamentos, áudio sem saturação e marcas dentro de um quadro sem deriva crescente. Exigir recorte suficiente para classificar 4K como nativo. Registrar a primeira falha e seu tempo. Revalidar após mudanças relevantes de iOS, app ou configuração.

O diagnóstico antigo por argumento de inicialização continua disponível para desenvolvimento. As medições de ProRes e perfis mistos ficam fora desta calibração 1080p.
