# Implementação da gravação dupla

> Registo histórico da versão 0.1.0. Consulta o [Daily Vlog 0.3.0](V0.3.0.md) e os [resultados da compilação 8](VALIDATION-0.3.md).


## Âmbito

O primeiro MVP usa uma única câmara traseira e microfone. Prioriza a lente grande angular física de 1× para evitar mudanças automáticas de lente. Não abre a câmara frontal. É um projeto autónomo. Todos os recursos e avisos necessários estão aqui. As referências externas podem permanecer fora do Mac que compila a aplicação.

## Módulos e adaptações

| Responsabilidade | Código da aplicação | Alteração principal |
| --- | --- | --- |
| App e interface | [AppCamApp](../App/AppCamApp.swift), [CameraScreen](../App/UI/CameraScreen.swift), [Viewfinder](../App/UI/Viewfinder.swift) | Duas vistas em simultâneo, comandos comuns e resultado por parte. |
| CameraCore | [CameraHardware](../App/Camera/CameraHardware.swift), [CaptureEngine](../App/Camera/CaptureEngine.swift) | Uma sessão, uma saída de vídeo, uma de áudio, lente e formato negociados no dispositivo. |
| FramePipeline | [ImagePipeline](../App/FramePipeline/ImagePipeline.swift), [MetalPreview](../App/UI/MetalPreview.swift) | Uma imagem de origem, um contexto Metal e apenas a última pré-visualização em memória. |
| AspectComposer | [Geometry](../Core/Geometry.swift), [Framing](../Core/Framing.swift) | Dois planos de recorte com transformação inversa para o foco por toque. |
| RecordingEngine | [PairRecorder](../App/Recording/PairRecorder.swift), [MovieChannel](../App/Recording/MovieChannel.swift), [ChannelPair](../Core/ChannelPair.swift) | Dois escritores reais, reserva conjunta, barreira de início e fecho independente. |
| AudioPipeline | [AudioPipeline](../App/Recording/AudioPipeline.swift) | Uma fila PCM limitada, amostras recortadas nas fronteiras, AAC mono ou estéreo em ambos os MOV. |
| MediaLibrary | [MediaLibrary](../App/Library/MediaLibrary.swift), [Segment](../Core/Segment.swift) | Índice atómico por par, deteção de órfãos, reprodução e exportação por ficheiro. |
| Diagnostics | [Conditions](../App/Diagnostics/Conditions.swift), [Adaptation](../Core/Adaptation.swift) | Estado térmico, pressão da câmara, espaço, cadência e perdas. |

## Imagem e relógio

A fila da sessão aplica as configurações e os controlos de hardware. Uma segunda fila serial processa amostras, transições e callbacks dos escritores. Não há uma tarefa por frame. A interface recebe fotografias do estado na fila principal. O contexto Core Image é partilhado e a publicação para a pré-visualização usa um bloqueio curto.

A saída YCbCr de 8 bits pede as dimensões integrais do formato. O código verifica as dimensões entregues. A rotação da ligação é zero. A orientação física vem de [RotationCoordinator](https://developer.apple.com/documentation/avfoundation/avcapturedevice/rotationcoordinator) e é aplicada uma vez ao grafo de imagem. Cada plano tem o tamanho exato do ficheiro correspondente, inclusive no eixo de 1080. A gravação é SDR Rec.709. As superfícies de saída BGRA provêm de dois pools limitados a cinco alocações por canal.

1. Ao armar, ler de novo a orientação, obter o formato atual do microfone e preparar os dois canais. Esperar por vídeo cujo PTS não anteceda o primeiro áudio disponível.
2. Iniciar os dois escritores no mesmo tempo absoluto T0 antes de consultar [o pool do adaptador](https://developer.apple.com/documentation/avfoundation/avassetwriterinputpixelbufferadaptor/pixelbufferpool). Evitar uma segunda subtração de T0.
3. Reservar as duas superfícies e verificar as duas entradas após renderizar. Uma recusa antes da escrita descarta o par. Se um append falhar, bloquear os pares seguintes. Não existe reversão atómica entre dois escritores.
4. Só avançar o fim confirmado após ambas as escritas. O áudio usa os PTS da sessão, sem relógio reconstruído por contagem de imagens. A fila admite até 96 pacotes e 750 ms. Um pacote que atravesse o limite móvel fica pendente. Sobreposições pequenas são aparadas.
5. Ao parar, os pares já admitidos foram processados em série. Fixar T1 no fim do último par, usando a duração da amostra ou o período negociado se necessário. Esperar até 350 ms pelo último áudio. Aparar PCM antes da escrita, pois [endSession pode ocultar amostras sem as remover](https://developer.apple.com/documentation/avfoundation/avassetwriter/endsession(atsourcetime:)).
6. Fechar os dois canais, reunir os resultados na fila serial e preservar o lado saudável. Uma nova parte só começa após os dois callbacks. No final, abrir cada MOV, validar pistas, dimensões, tempos e a primeira amostra descodificada de vídeo e áudio. A validação integral requer o ensaio de regressão.

## Política de recursos

- O perfil 1080p30 é o ponto de partida. Para preservar detalhe, a seleção favorece uma fonte UHD mesmo quando a saída é Full HD. Eco pede uma fonte 1920 × 1080 e reduz o débito. As taxas são alvos sujeitos às decisões dos codificadores.
- Duas janelas consecutivas de pelo menos dois segundos com cadência inferior a 90% da meta ou mais de 5% de perdas ativam a redução. Um bloqueio de vídeo prolongado ou uma recusa do codificador também podem reduzi-la.
- Em sobrecarga, 4K60 passa para 4K30, depois 1080p30 e Eco. 1080p60 passa para 1080p30 e Eco. Saltam-se modos indisponíveis. O nível sério do sistema ou da câmara escolhe o perfil térmico mais baixo elegível, mesmo durante a pré-visualização. No nível crítico fecha-se a tomada. Os limiares são iniciais e devem ser calibrados no iPhone.
- A disponibilidade de disco é lida no dispositivo. O cálculo usa o espaço livre atual. A estimativa inclui duas pistas de som e margem de 10%. Reserva-se o maior de 300 MiB e 25 segundos estimados para fechar. Para começar exige-se pelo menos 600 MiB e a reserva mais 15 segundos.
- O vídeo com estabilização padrão pode ter menor campo de visão. As duas pré-visualizações usam a própria saída estabilizada. A app não altera resolução, cadência nem orientação a meio de um ficheiro.

## Privacidade e recuperação

Só são pedidos câmara, microfone e adição a Fotos. O [manifesto](../Resources/PrivacyInfo.xcprivacy) declara espaço em disco para verificar a capacidade de escrita e apresentar o tempo estimado, segundo os [motivos documentados pela Apple](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons). Não há localização, recolha remota, bibliotecas de análise ou sincronização externa.

O índice fica em JSON separado por parte. Ao encontrar um MOV sem índice válido, a app preserva o índice danificado, tenta abrir o vídeo e sinaliza recuperação. Uma gravação interrompida à força pode não ser recuperável. O intervalo de fragmentação de cinco segundos não garante recuperação. A exportação guarda estado pendente antes da cópia. Se o processo terminar antes da confirmação, é necessária confirmação manual para repetir.
