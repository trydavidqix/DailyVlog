# Daily Vlog · Câmera dupla

## Demonstração completa em um arquivo

Abra [AppCam.html](AppCam.html) diretamente no navegador. O arquivo inclui as telas, as ilustrações, o ícone, as animações e as licenças. Pode ser movido sozinho. No computador, use o menu lateral. Em uma tela pequena, abra os ajustes no topo da câmera.

Em **Frente + atrás**, toque no botão ao lado de Ajustes ou pressione **V** para alternar entre a frontal flutuante e a tela dividida. As setas ao lado do botão de gravação invertem as posições. Durante a gravação, essas trocas afetam apenas a prévia. Na tela dividida, os vídeos ficam um acima do outro em pé e lado a lado com o aparelho deitado.

1. Altere as proporções da traseira e da frontal, grave um take simulado e reveja as duas saídas. Para explorar ProRes, escolha só a traseira em **Câmeras e formatos**.
2. Na sessão **Farol**, o take 002 permite combinar as câmeras e o 001 tem duas partes com cortes independentes. Em **Projetos e sessões**, selecione **Bastidores** para ver uma foto dupla.
3. Ajuste o sinal de exemplo em **Áudio e voz**. Em **Diagnóstico**, experimente uma condição crítica ou pouco espaço para ver os avisos.

A simulação não acessa câmera, microfone ou Fotos. O player ilustra o tempo de reprodução por meio das cenas de exemplo. A exportação não gera mídia nem envia dados. As alterações da demonstração são descartadas ao recarregar.

Para atualizar o arquivo, execute `python Scripts/build-preview.py` na raiz. O código fica em `studio.js`, `glass.css`, `studio.css` e `studio-nav.html` e reutiliza a câmera da prévia abaixo. Execute `node Scripts/test-app-preview.cjs` para testar os fluxos offline com Chromium e Playwright Core.

## Prévia anterior da câmera

Abra [a prévia com as duas câmeras](index.html?dual=1) localmente no navegador ou veja a [demonstração de 12 segundos](demo.mp4). O nome exibido do AppCam continua sendo Daily Vlog. O cabeçalho usa o ícone original do projeto. O farol representa a traseira e o retrato ilustra a frontal. Imagem, áudio, armazenamento e sensores são simulados. A prévia roda offline e descarta os takes simulados quando a página é recarregada.

![Câmera pronta, gravando e pausada](layout.png)

## Controles

- Ative **Frente + atrás** para preparar dois arquivos independentes com o mesmo áudio. Toque em **Traseira** e **Frontal** para escolher 16:9 ou 9:16 separadamente. As duas podem ficar na mesma orientação. A escolha fica bloqueada na gravação e na pausa.
- Desative **Frente + atrás** para usar os dois recortes de uma câmera. Na horizontal, o menu de câmeras também oferece a troca.
- Use **Espaço** para gravar ou encerrar e **P** para pausar ou retomar. Com foco de teclado num botão, Espaço aciona esse botão.
- Use **V** para alternar os visores ou **R** para girar na área de trabalho.
- Toque na imagem para focar. O botão de recorte numa imagem afeta só aquele visor. A seleção de lente altera os dois.
- O cronômetro conta a duração útil. Em pausa, **Retomar** fica lilás e o quadrado vermelho continua disponível para encerrar.

## Aplicativo e prévia

[CameraScreen.swift](../../App/UI/CameraScreen.swift) e [Viewfinder.swift](../../App/UI/Viewfinder.swift) usam SwiftUI. Os visores preservam a alimentação Metal e os gestos de foco e recorte. A barra superior mostra projeto, take, duração e perfil. As ações de seguimento, lanterna e troca frontal ficam no menu de opções. O alerta de ampliação e as mensagens de recuperação continuam no app. As novas animações de controles e foco são desativadas com Reduzir Movimento ou pressão séria.

A prévia cobre as interações principais. Seus menus são simplificados e a duração é calculada no navegador. No iPhone, o gravador confirma cada transição e o cronômetro acompanha os quadros gravados. O teste visual no navegador não mede a fluidez do iOS.

Apenas a prévia usa [Motion](https://motion.dev/docs/quick-start) 12.23.24, arquivo `dist/motion.js` do [pacote npm](https://www.npmjs.com/package/motion/v/12.23.24), com integridade SHA-512 conferida e [licença MIT](MOTION-LICENSE.md). Nenhum pacote foi adicionado ao alvo iOS.

## Duas câmeras no iPhone

O modo de vídeo frontal + traseira começa solicitando 1080p30 SDR. A sessão MultiCam valida formatos, custo de hardware e encoders disponíveis. O perfil ProRes escolhido para uma câmera fica guardado. A prévia web não determina quais combinações o iPhone aceita.

Os identificadores internos H e V ainda identificam os dois canais dos arquivos antigos. O novo campo `layout` no perfil define a orientação de cada canal. A biblioteca identifica a câmera e a proporção de cada vídeo. A troca de visores afeta a apresentação e preserva os arquivos.

## Validação de 19/12/2026

- `node Scripts/test-camera-preview.cjs` passou no Chromium com animação normal e reduzida. Verificou três disposições em seis tamanhos, cronômetro, retomadas rápidas, encerramento em pausa, formato e recorte independente. Testou também as quatro combinações de proporção da frontal com a traseira, em pé e deitado, e o bloqueio durante a gravação. Requer Playwright Core e Chromium locais. A variável opcional `PLAYWRIGHT_CORE` aceita o caminho do módulo.
- `swift test -c debug` e `swift test -c release` passaram com 108 testes por configuração no Swift 6.1.3 em Linux. O teste de 30 e 60 minutos usa o cálculo de retomada compartilhado com [PairRecorder](../../App/Recording/PairRecorder.swift), relógio inteiro de 48 kHz e dois destinos simulados. Veja também as [medições dos arquivos no Windows](../auditoria/PAUSAS.md).
- `python3 Scripts/test-recorder.py --prepare-only` verificou a montagem e a sintaxe do alvo de testes. O parser Swift também leu os arquivos da interface. Compilação iOS e execução de AVFoundation e Metal seguem pendentes.

## Próxima validação Apple

No Mac, rode `python3 Scripts/test-recorder.py` para testar pausas sucessivas em 60/30 fps e ProRes LT nas duas orientações. O caso LT divide pacotes de áudio nas bordas do corte e compara o PCM decodificado amostra por amostra. Rode também `bash Scripts/test-simulator.sh` no ambiente configurado.

No iPhone, teste as quatro combinações, confirme a origem de cada imagem e as dimensões dos MOVs, compare o áudio e verifique a restauração do perfil de câmera única. Confira o tamanho dos controles, a leitura de avisos, a rotação e Reduzir Movimento. Grave duas saídas com um evento visual e sonoro antes e depois de cada pausa. Verifique os tempos e o áudio dos arquivos salvos, inclusive ao encerrar em pausa. Acompanhe temperatura, FPS e espaço livre durante uma gravação prolongada.
