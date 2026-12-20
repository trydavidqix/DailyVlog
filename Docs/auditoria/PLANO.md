# AppCam · Plano de implementação por PR

Base e referências de linha em [AUDITORIA.md](AUDITORIA.md). HEAD a6d1ef3, árvore local 0.3.0 (16). **Plano original da auditoria.** O andamento posterior está no fim deste arquivo. Antes de cada PR, comparar HEAD, alterações locais e arquivos afetados com a impressão da auditoria. Se mudaram, reconferir apenas o fluxo afetado. Trabalhar sobre a árvore que contém os builds locais, sem descartá-los.

## PR 01 · Proteger a última cópia local

**A01 · P0 · P · sem dependências.** Corrigir a decisão que informa se os originais foram entregues a Fotos. O mesmo erro alimenta o texto de sucesso e o alerta antes de excluir. Não esperar por Xcode para revisar a regra. Exigir testes nativos antes de considerar a integração verificada.

**Cenário mínimo para demonstrar antes de corrigir**

1. Em `Tests/DeviceTests/PairRecorderTests.swift`, no bloco iOS, usar `makeDirectory()` e `SegmentKey()`, como em `testLibraryIsolatesCorruptLegacyIndexAndKeepsOrphan` (908–928). Usar H e V gerados no diretório de teste pelo cenário `testSimultaneousMoviesAtNonzeroTime` (116–193) ou arquivos sentinela para testar só o índice. Registrar bytes ou hashes no início. Nunca chamar o caminho padrão de Documents.
2. Criar uma pasta vazia **no caminho** `SegmentFiles.receipt(key, in: folder)` para induzir erro em Data(contentsOf:). Confirmar que entrou no ramo ML:64–70 e que o recibo não foi movido. Se a plataforma tratar a pasta de outra forma, injetar erro de leitura apenas nesse teste. Carregar com `SegmentStore.shared.load(in: folder)`. Esperar um item com H e V incertos e playable vazio. Esse estado é válido para recuperação.
3. Testar a decisão de apresentação isoladamente, sem instanciar PhotoKit nem executar exclusão. Usar uma função interna que receba segmentos e IDs e seja chamada pelo próprio `MediaLibrary.unsaved` e pela revisão. Se necessário, primeiro deslocar a expressão atual sem mudar seu comportamento para observar a falha. Não testar uma réplica desconectada. Com mensagem inicialmente vazia, demonstrar que zero envios chega à confirmação genérica de TR:304 e ML:417–422 retorna falso.
4. Adicionar casos puros em `Tests/CoreTests/TakeTests.swift` junto a `testCompleteRequiresTwoFilesBothTracksAndInspection`. Separar a conclusão de uma gravação da confirmação da cópia. O estado local do player não é autoridade sobre Fotos.

| Estado de originais na parte selecionada | Sucesso do par | Aviso forte antes de remover |
|---|---|---|
| Índice ilegível, nenhum lado acessível ou nenhuma parte encontrada | nunca | avisar ou bloquear se o alvo não puder ser identificado |
| H salvo, V local, ausente do recibo ou ilegível sem confirmação | não | sim |
| Qualquer pending, uncertain ou falta de estado | não | sim |
| H e V com entrega confirmada num recibo válido | permitido, sem afirmar visibilidade atual | não, manter confirmação normal |
| Duas partes e só a primeira confirmada | apenas para a primeira | sim para o take inteiro |

**Alteração mínima proposta**

- Em `Core/Segment.swift:51–92` usar uma propriedade calculada sobre VideoSide.allCases e exported. Exigir .saved explícito em ambos para afirmar que o par foi entregue. Não usar allSatisfy sobre uma lista vazia de lados ou partes. Manter `isComplete`, Codable, chaves legadas e arquivos intactos.
- Em `App/Library/MediaLibrary.swift:417–444` consultar todas as partes dos IDs que seriam excluídas. Tratar incerteza de forma conservadora. Em `App/UI/TakeReview.swift:298–305` retirar sucesso por ausência de erro. Após await consultar o recibo atual por ID. Exibir indisponibilidade, entrega parcial ou incerteza quando apropriado. Conservar erro específico. Continuar permitindo salvar o lado válido.
- Manter as duas confirmações em `TakeReview:72–82` e `App/UI/LibraryScreen.swift:113–128`. Se seleção ou conjunto de partes mudar entre aviso e comando, exigir nova confirmação. Não alterar SegmentStore.delete, PhotoKit, codecs, permissões nem recuperação de índices. Não contar cópias cortadas como originais.

**Validação sugerida** — executar C com filtro TakeTests antes e depois, depois C completo e S, definidos abaixo. Verificar os dois pontos de entrada em ambiente isolado com as decisões de apresentação testadas e botão Cancelar. Critério de passagem — matriz inteira verde, zero mensagens de par salvo sem prova dos dois lados, nenhum envio ou remoção na simulação de índice inacessível, bytes originais inalterados e par salvo sem nova solicitação. Não aceitar teste de integração pulado como prova.

**Risco e reversão** — aviso adicional em recibos antigos. Preferir texto “cópia não confirmada” a afirmar ausência em Fotos. Se houver regressão, retirar apenas a alteração de apresentação e manter a ação destrutiva indisponível no estado indeterminado até revisão. Nenhuma migração a desfazer.

## Comandos e convenções para os demais PRs

Todos os comandos deste plano são **sugeridos para depois da aprovação**. Os efetivamente executados nesta auditoria constam no relatório. P, M e G significam esforço pequeno, médio e grande. Usar em macOS um diretório de trabalho descartável com os fontes locais aprovados, sem documentos de usuário. Cada execução recebe um temporário próprio. Não chamar CI, instalar nem usar uma biblioteca real para validar estes PRs.

| Chave | Comando ou procedimento |
|---|---|
| C | `swift test --scratch-path "$(mktemp -d)/spm"` e, para regressão de aritmética, a variante `swift test -c release --scratch-path "$(mktemp -d)/spm"`. Acrescentar `--filter TakeTests` ou o nome do caso para isolar |
| S | `RUNNER_TEMP="$(mktemp -d)" bash Scripts/test-simulator.sh` com Metal. Localizar o xcresult nesse temporário e conferir casos obrigatórios com `xcrun xcresulttool get test-results tests --path "$RESULT"` após definir RESULT. O esquema não abre a câmera |
| B | `plutil -lint -- App/Info.plist Resources/PrivacyInfo.xcprivacy AppCam.xcodeproj/project.pbxproj` e `RUNNER_TEMP="$(mktemp -d)" bash Scripts/build-ipa.sh` em outro temporário. Só IPA sem assinatura |
| N | Depois de tornar a bancada Mac reproduzível no PR 07, executar o comando local documentado por esse PR para os três casos de rajada e ensaios adicionais. Hoje não há alvo macOS audiovisual entregue. Não substituir por C |
| F | Ensaio físico isolado descrito no final, somente em nova execução autorizada |

Todos os PRs exigem `git diff --check`, revisão de mudança restrita aos arquivos indicados e preservação dos testes anteriores. Em falha, parar a linha dependente, reverter somente a mudança do PR em revisão e manter a evidência sintética. Nenhuma reversão envolve apagar dados ou desinstalar o app.

Abreviações dos caminhos nas fichas — ML = App/Library/MediaLibrary.swift, TR = App/UI/TakeReview.swift, LS = App/UI/LibraryScreen.swift, PS = App/Library/ProjectStore.swift, CE = App/Camera/CaptureEngine.swift, gravador = App/Recording/PairRecorder.swift, PT = Tests/DeviceTests/PairRecorderTests.swift. As linhas detalhadas e defesas já existentes estão no ID correspondente da auditoria.

## Sequência proposta

### PR 02 · Seleção visível

**A02 · P1 · P · após 01.** LS.orderedTakes, takeHeader e diálogos. Recalcular a interseção da seleção com takes visíveis após filtro ou mudança de favorito e congelar os alvos do diálogo. Não mudar a ordenação ou remoção no disco. **S** com teste de decisão em memória A não favorito + B favorito, filtrar, tirar estrela e cancelar. Avançar se nenhum ID invisível chegar a apagar ou favoritar e zero selecionados desabilitar ações. Risco de perder seleção intencional. Reversão — isolar apenas o ajuste da seleção e suspender exclusão sob filtro se necessário.

### PR 03 · Resultado manual por saída

**A03 · P1 · M · após 01, integrar depois de 02 por LS.** TR.saveToPhotos, LS.movieActions, ML.export e setPhotoState. Reaproveitar a confirmação de uncertain como decisão, sem abrir permissão de leitura. Devolver resultado por lado e agregar após o último await. Não modificar autoExport ou combinar arquivos. **S** com entrega substituída, permissão negada, cancelamento, sucesso H/falha V, inverso, falha de confirmação após cópia e repetição. Avançar com zero reenvios sem decisão, uma chamada por lado autorizado e nenhuma falha escondida. Risco de cópia duplicada. Reverter a coordenação, conservar recibos pendentes e acesso manual unitário.

### PR 04 · Recuperar lado novamente acessível

**A04 · P1 · M · após 01, serializar com 03 em ML.** ML.SegmentStore.load/inspect, LS.segmentRow e PT.testLibraryIsolatesCorruptLegacyIndexAndKeepsOrphan. Oferecer reinspeção sob demanda para falhas transitórias, preservar issues de origem, não recodificar nem reexportar. Testar em **S** com par sintético, V inválido substituído pelo válido, V ausente restaurado e duas reaberturas. Avançar quando V voltar a tocar, H e estados Fotos permanecerem iguais e repetir não gerar novas cópias. Risco de I/O ao abrir a lista. Reverter o gatilho de retentativa, sem tocar no formato persistido.

### PR 05 · Preservar o livro de projetos

**A05 · P1 · M · independente de 02–04.** PS.ProjectStore.init/change/save, App/UI/ProjectsScreen.swift e App/AppCamApp.swift, testes em PT no bloco iOS. Separar ausência de leitura negada e corrupção. Confirmar isolamento do índice antes de habilitar substituição. Escrever a cópia e reportar erro antes de tratá-la como salva. Não impedir gravação dos MOV por falha de metadados. **S** com file: temporário, falha de leitura, move negado, pai ausente, sucesso após recuperação e reabertura. **C** para ProjectBookTests. Avançar com zero sobrescritas indevidas, falha visível e persistência demonstrada após retry. Risco de estado visual divergente. Reverter o novo caminho de gravação e manter o índice inacessível em modo de leitura.

### PR 06 · Fixar o corte durante a exportação

**A06 · P1 · M · após 03 e 05.** TR.prepare/load/stopPlayback/combine, PS.TrimExport. Capturar ID da parte, intervalo e operação, associar observer ao player que o criou, descartar retorno obsoleto após cada suspensão. Adiar ações até carregar o intervalo, serializar fechamento e limpeza do temporário dessa operação. Não trocar o preset de passagem direta. **S** com continuação controlada entre H/V, mudança A→B, edição, fechamento e conclusão atrasada. Avançar se ambas as saídas usarem o mesmo corte solicitado, nada antigo reaparecer e nenhum original for enviado no lugar do corte. Risco de temporários retidos. Reverter coordenação e desabilitar mudanças enquanto houver operação pendente.

### PR 07 · Tornar o ensaio audiovisual discriminante

**A17 · P1 · M · independente da biblioteca. Só testes e instruções de bancada.** PT.audioPacket, decodedTimes, verifySound, checkProResBurst e checkLiveWriter. Não mudar o gravador, capacidade da fila, margens ou perfis. Manter XCTest e os geradores atuais de geometria.

1. Partir de índices inteiros para 30 fps e 48 kHz, origem não nula, 1600 quadros PCM por imagem. Calcular o esperado independentemente da função que produz os PTS. Ler ASBD, canais, bytes por quadro, PTS e decodificar H/V. Embutir código binário legível na região comum, com marcadores acústicos distintos. Separar amostras de preenchimento/edição AAC da informação útil.
2. Gerar controle limpo, quadro 4 substituído pelo 2 com mesmo PTS, áudio adiantado e atrasado em 156 quadros num único lado. Exigir que cada mutação seja detectada no lado certo sem sinalizar o outro. Conservar ensaio rápido, executar os longos de forma explícita. Não copiar o gerador Python para o produto.
3. Para **N**, primeiro recuperar ou documentar a montagem nativa macOS a partir dos fontes elegíveis em pasta temporária, sem abrir credenciais ou usar dados reais. PT importa AppCam, portanto `swift test` na raiz não executa esses testes. Validar o comando da bancada com `swift test --package-path "$HARNESS" --scratch-path "$(mktemp -d)/spm" --filter PairRecorderTests` apenas se HARNESS tiver um pacote de teste com módulo AppCam. Se não existir, ensaiar um pacote temporário sem dependências, módulo AppCam com os nove Core/*.swift, os cinco App/Recording/*.swift e App/FramePipeline/ImagePipeline.swift, alvo XCTest para PT. Esse recorte é candidato por inspeção dos imports e flags, ainda não compilado. Resolver e registrar dependências indispensáveis na montagem antes de aceitar N. Não alterar os alvos do produto ou duplicar suas fontes no repositório.
4. **C, S e N.** Conferir os cinco PTS da rajada e ticks 0,29,30,31, depois 65 e 66 s. Para entrada uniforme, exigir 1.950 e 1.980 identidades por lado, sem repetição ou lacuna e PCM de referência com 3.120.000 ou 3.168.000 quadros por canal. Relatar duração AAC e marcadores sem mascarar falha experimental de 1 ms. Distinguir processamento offline, 30 Hz de parede e injeção acima da capacidade.

**Avanço** — controle válido aceito e três mutações rejeitadas com diagnóstico por lado. Para mídia longa exigir log reproduzível da configuração real. Risco de testes lentos e falso positivo por compressão. Reverter apenas o oráculo novo se o controle limpo falhar, preservar os exemplos e não relaxar testes existentes.

### PR 08 · Honrar ProRes até o primeiro par

**A07 · P1 · M · após 01, independente de 07 para a máquina de estados.** CE.record/handle/close/afterClose/configure, Core/TakeSequence.swift e Tests/CoreTests/TakeTests.swift. Distinguir “nenhum par confirmado no take” de nova parte após gravação válida. Se há divergência ProRes antes do primeiro par, encerrar a tentativa, preservar o solicitado e voltar à decisão explícita. Não bloquear a redução protetora após início nem remover vídeo parcial. **C + S**, falha capacity ao abrir V, calor entre toque e arm, falha após um par, stop durante adaptação. Avançar com zero partes de perfil divergente iniciadas sem autorização antes do primeiro par, uma redução válida depois e zero reinícios após stop. Risco de ciclo de reconfiguração. Reverter só a política nova e manter início divergente bloqueado.

### PR 09 · Confirmar a ampliação no enquadramento efetivo

**A08 · P1 · M · após 08.** App/UI/CameraScreen.swift.dock e diálogo, CE.refreshOrientationAndArm/consume, Core/Framing.swift ViewCrop.plan. Derivar a decisão da mesma geometria usada pelo primeiro par. Se divergir do consentimento, retornar à prévia e exigir nova ação. Não criar segundo cálculo de zoom nem alterar captura já iniciada. **C** com GeometryTests e CaptureTests, **S** com rotação entre toque e snapshot nos dois eixos. Avançar com zero primeiras escritas ampliadas sem confirmação, uma confirmação válida permite começar e perfil nativo não pergunta. Risco de reapresentar diálogo. Reverter ligação ao snapshot e suspender início enquanto orientação estiver indefinida.

### PR 10 · Limitar o PCM admitido após a parada

**A09 · P1 · M · após 07, serializar testes compartilhados.** Gravador.receiveAudio, receiveSensors, finish, settlePause e drainAudio. Em PT, num mesmo bloco serial, admitir par LT com Metal pendente e áudio suficiente. Pedir finish, injetar formato diferente depois do limite e, em outro caso, 22 pacotes adicionais. Reproduzir a falha antes de editar. Definir teto do último vídeo admitido incluindo fila, GPU e compressão. Preservar o limite de escrita pelo último grupo confirmado, e ignorar material estritamente fora da janela antes da validação de formato. Não ignorar mudança de relógio ambígua, silêncio real ou pacote necessário. **S + N**, com áudio curto, pacote cruzando o fim, erro dentro da janela, pausa, VT e parada dupla. Avançar quando excesso não alterar o recibo, defeito interno ainda for detectado e a nova sessão começar limpa. Risco de cortar a cauda. Reverter somente a guarda de admissão se a decodificação regredir.

### PR 11 · Impedir reconfiguração sobre gravação pausada

**A10 · P1 · P · após 08, serializar com 09 em CE.** CE.consume/configure/togglePause e teste de decisão em PT iOS. Aceitar retorno automático SDR apenas com prévia livre, fechar uma vez em falha com take e ignorar nova tentativa durante fecho. Não alterar conversão ou tags. **S** com ausência simulada de HLG/Log em ready, pausing, paused, closing e checking. Avançar com zero arm sobre o gravador aberto, uma conclusão por chave e recibo do perfil original. Risco de perder fallback válido na prévia. Reverter guarda e restringir acionamento da pausa nessa condição até revisão.

### PR 12 · Exibir retomada somente após progresso confirmado

**A11 · P2 · M · após 10 e 11.** Gravador.resumedPair/confirmVideo e CE.confirmStartIfReady. Guardar o ponto confirmado da pausa e observar o avanço dos quadros previstos pela cadência e o fim do áudio escrito além do corte. Não exigir duas imagens por tick quando o divisor legítimo prevê uma. Manter timeout e desconto temporal. **S + N** com GPU retida, áudio adiantado, recusa inicial, parada antes da conclusão e retomada em tick ímpar. Avançar quando nenhum estado recording antecipar o progresso e o tempo não incluir pausa. Risco de espera em cadência mista. Reverter só o critério de apresentação e preservar a barreira.

### PR 13 · Persistir Repor corte

**A14 · P2 · P · após 05 e 06.** TR.transport, setTrim/saveTrim e Tests/CoreTests/ProjectBookTests.swift. Persistir nil quando a parte atual for reposta e indicar edição temporária no legado. Não associar takes antigos a outra cena. **C + S** com duas partes, cortar, repor e reabrir. Avançar se só a escolhida ficar sem corte e nenhum MOV mudar. Risco de apagar corte da parte anterior. Reverter ligação ao botão e manter serialização intacta.

### PR 14 · Validar som da composição

**A15 · P2 · P · após 06.** PS.CombineExport.export e TR.canCombine/combine. Exigir pista H e destino de áudio antes de anunciar composição com som. Informar quando indisponível, sem mudar automaticamente para V. **S** com dois vídeos sintéticos SDR, H mudo e V audível, depois par válido e corte. Avançar se o primeiro caso não exportar em silêncio e o controle contiver uma trilha audível. Risco de recusar material recuperado. Reverter a validação nova mantendo a opção indisponível para som não confirmado.

### PR 15 · Mostrar o codec resolvido

**A16 · P2 · P · após 04 e 12 para estabilizar LS e CE.** LS.CameraDetails, App/Camera/CameraState.swift, App/Recording/{RealtimeEncoder,MovieChannel}.swift. Expor os valores do EncoderPlan que foi selecionado, com indicação de previsto quando faltar medição. Não consultar cache no corpo SwiftUI nem alterar a estratégia. **S** com survey falso avcPeak, hevcAVC, padrão sem medição, LT e HQ, comparar saída por lado com o plano e com FourCC quando possível. Avançar sem divergência nos cinco casos e sem nova seleção do encoder. Risco de rótulo obsoleto. Reverter a publicação e rotular apenas o perfil solicitado.

### PR 16 · Medir intervalos PCM sem alterar a gravação

**A19 · P2 · P · após 07 e 10.** App/Recording/AudioPipeline.swift enqueue/drain/slice e PT.testOverlappingPacketSplitsAtPreviousExclusiveEnd. Instrumentar primeiro no teste a contagem inteira de intervalos por canal, sobreposição, lacuna e corte das bordas. Não corrigir som, mudar recibos nem limiares. **S + N**, PTS [0,1600,3200] e [0,1599,3200], e pausa. Avançar com 4800 contra 4799 quadros, segundo caso identifica +1/−1 sem marcar a pausa. Risco de contar por valor estéreo. Reverter só a medição se houver falso positivo.

### PR 17 · Alinhar manifesto ao uso real

**A13 · P2 · P · independente.** Resources/PrivacyInfo.xcprivacy e Scripts/verify-ipa.py. Confirmar que os dois consumidores usam somente o domínio próprio, declarar UserDefaults com motivo aplicável e manter motivos de disco. Testar presença da categoria separadamente da igualdade de cópia. Não mudar coleta, permissões nem ID. **B** e fixtures iguais na origem e pacote mas sem a categoria em cópia isolada. Avançar se a inválida falhar e o pacote válido conservar identidade e avisos. Risco de motivo inadequado. Reverter apenas essa mudança e aguardar revisão antes de qualquer distribuição.

### PR 18 · Explicitar o que o simulador realmente executou

**A12 · P2 · P · após 07.** Scripts/test-simulator.sh e .github/workflows/ios.yml. Examinar a árvore xcresult por identificador de caso obrigatório e diferenciar indisponível de falha. Distinguir execução S de N, manter execução manual, restrição de branch, cota e retenção. Não exigir casos macOS no simulador. **S** e `bash -n Scripts/test-simulator.sh` com validação isolada dos resumos e árvores. Avançar quando um caso crítico pulado ou ausente não produzir aprovação integral, execução completa passar e operação somente build continuar independente. Risco de mudança no formato xcresult. Reverter o filtro novo e exigir conferência explícita da árvore.

### PR 19 · Reusar a transação de Fotos

**A20 · P3 · P · após 03 e 04, somente refatoração.** ML.export delega a PhotoDelivery.save com lista de um URL, tipo vídeo e data atual do segmento. Deixar estados, mensagens e confirmação no chamador. Não combinar transações de lados manuais nem modificar o envio automático. **S** com substituto de PhotoKit verificando data, contagem, recurso, shouldMoveFile=false, negação e erro posterior à cópia. Avançar se uma única definição criar o pedido com comportamento idêntico em foto, par, lado e corte. Risco de mudar a ordem do erro. Reverter a delegação, manter os testes.

## Investigações e itens adiados

### F · A18 · LT duplo em aparelho

**P2 · M · após os controles de 07 e ajustes relevantes de 08–12.** Investigação primeiro, sem alterar limites. App/Diagnostics/CameraTrial.swift TrialStep.steps/TrialSession.inspect, CE.assess, Core/Adaptation.swift QualityPolicy.recording, PT.testOnDeviceTrialOnlyUsesRequestedProfilesAndRealDurations. O modo long atual verifica o cenário misto a 60. Não reutilizar seu veredito para LT duplo. Não prolongar um teste automaticamente.

1. Em nova execução autorizada, usar aparelho de teste sem mídia pessoal, confirmar modelo, iOS, build/hash, bateria, alimentação, espaço, lente, estabilização, brilho, iluminação e níveis iniciais de sistema e câmera. Registrar apenas agregados. Preparar carta e áudio de teste com referências comuns visíveis e audíveis. Não usar pessoas ou dados reais.
2. Em vídeo normal com política de produção, principal 1×, sem zoom digital ou correção de horizonte, iniciar frio e deitado em landscapeLT. Repetir em pé com portraitLT. Para cada orientação, rodada curta de partida e depois 65 e 66 s sob condições comparáveis, se seguro. Não provocar calor nem esgotar disco. Parar ao atingir proteção ou aviso. Comparação HQ apenas se autorizada e em condições equivalentes, acumulando três rodadas por condição quando viável.
3. Separar teste em tempo real de teste com espera de GPU. Marcar início, 1 s, meio e fim. Reabrir os dois MOV isolados, verificar apcs/apcs, H 3840×2160 + V 1080×1920 ou H 1920×1080 + V 2160×3840, recorte, PTS, IDs visíveis, correlação dos marcadores sonoros e extremos por canal. Para os arquivos descartáveis usar `ffprobe -v error -show_streams -count_frames -of json "$MOV"` e `ffprobe -v error -show_frames -show_entries frame=media_type,best_effort_timestamp_time,nb_samples -of csv "$MOV"`. Conferir conteúdo decodificado e correspondência dos marcadores, pois contagens isoladas são insuficientes.
4. Capturar tempo até primeira redução, quantidade de partes, pressão máxima, memória, CPU/GPU, profundidade e rejeições por causa, bytes/min e diferença de marcadores H/V e A/V no início/meio/fim. Usar Instruments quando possível. Informar mediana e faixa entre rodadas. Não exigir número fixo de quadros de um sensor de relógio real. Calcular com PTS e cadência efetiva. Registrar diferença contra 1 ms experimental sem promovê-la a requisito.
5. Avançar somente com leituras independentes, nenhum falso sucesso, ambos os arquivos íntegros, sem perda inexplicada e sem divergência do perfil anunciado. Se houver divisão, reportar a duração sustentada até a primeira redução. Se o limite térmico não ocorrer, a exceção de temperatura permanece sem prova. Não desabilitar proteção para concluir teste. Risco de calor ou armazenamento. Reversão — interromper a rodada e sair do cenário de teste. Sem atualização, remoção ou ação no aparelho nesta auditoria.

### Investigação I · A21 · Cancelamento de diagnóstico

**P2 · P · independente, somente caracterização.** TrialCoordinator.receive/deadline/cancel/finish em App/Diagnostics/CameraTrial.swift e CE.record/summarize. Planejar dublê de pedido recusado e controle aceito. Em **S** entregar snapshot pronto, interromper antes de processar record, cancelar e disparar vencimento programaticamente, invertendo depois a ordem. Exigir uma conclusão, idle timer e monitor restaurados, zero gravações fantasmas. Se ficar preso, propor separadamente contrato de aceite ou recusa. Caso contrário, encerrar a hipótese e manter proteção atual. Risco de dublê irreal. Remover apenas a instrumentação se inválida. Sem PR corretivo antecipado.

### Adiado · A22 · Limite de numeração

**P3 · P · depois de 05, se houver necessidade de endurecer índices locais.** Baixa plausibilidade por uso normal. Em Core/Segment.swift ProjectBook.normalize/begin e Tests/CoreTests/ProjectBookTests.swift, testar contador extremo em processo de teste isolado com **C**. Preservar entradas e apresentar erro recuperável sem calcular Int.max + 1. Sem renumeração nem migração. Risco de repetir número. Não avançar se houver colisão. Reverter só a validação nova mantendo o índice inválido sem escrita.

## Dependências, paralelismo e aceitação

- Prioridade inicial única do PR 01. Depois, 02→03→04 na biblioteca. 05 pode seguir em paralelo se os testes iOS forem integrados sem sobrepor PT. 06 depende de 03 e 05. 13 e 14 tocam TR e devem entrar em sequência.
- A bancada 07 pode ser preparada em paralelo com 02 em arquivos distintos. Integrar alterações em PT uma por vez. 08 pode avançar após o primeiro PR sem aguardar medição longa. 09 e 11 compartilham CE. 10 depende da caracterização de 07. 12 espera 10 e 11. 15 espera a estabilização de LS e CE. 16 depende de 07 e 10.
- 17 é independente do código Swift. 18 depende de 07, sem ativar o workflow remoto. 19 depende de 03 e 04 e é separado das correções de resultado. F e I são verificações, não autorização para executar em aparelho. Cada ID tem um único destino principal.
- Condição geral de passagem — teste de regressão falha antes e passa depois em caso de defeito, ou comparação de comportamento equivalente em refatoração. Registrar falha do produto, da fixture e do ambiente em campos separados. Se faltar Metal, macOS, diagnóstico ou aparelho, deixar o respectivo resultado pendente.

## Cenários de regressão transversais

| Fluxo | Execução futura | Sinal de aprovação |
|---|---|---|
| Parada imediata, repetida e novo take | C/S/N, terminar antes do primeiro PCM, durante preparação, após ticks 0/29/30/31 e durante adaptação. Entregar callback antigo após criar nova chave | Um fechamento por par, um retorno por solicitante, sem alteração do take novo e sem sucesso vazio |
| H aceita, V recusa ou falha ao finalizar | S/N, injetar falha no primeiro grupo e depois de vários, bruto e comprimido, inverter H/V | Ambos recebem fechamento, lado escrito preservado e reaberto quando válido, resultado parcial, zero importação automática, sem prometer áudio quando faltar |
| Disco baixo e interrupção | C/S com espaço desconhecido, mínimo ±1, reserva ±1, ENOSPC em recibo e escritor, interrupções e retorno do segundo plano | Abaixo da reserva encerra, no mínimo pode iniciar com os demais pré-requisitos, nenhum recibo falso, próxima sessão acessível |
| Permissões, foto e entrega | S com substitutos, negar câmera, microfone ou adição a Fotos separadamente, falhar o segundo JPEG | Vídeo sem microfone bloqueado, foto elegível sem áudio, contagem local correta, nenhuma remoção de originais |
| Preferências, controle e interface | C/S, JSON legado e inválido, HQ→LT uma vez, HQ posterior, rotação e toque nas bordas, PiP, timelapse | Eixo e escolha preservados, sem zoom cruzado inesperado, tempo acelerado com silêncio apenas no modo declarado |
| Hardware e custo | F, lente, foco, estabilização, níveis, rastreamento de alvo de teste, MultiCam elegível, rota só de saída e troca USB/Bluetooth com PCM igual ou diferente | Registrar rota sem identificador, conferir sincronismo e aviso, sem alegar fidelidade HDR/Log apenas por tag. Para otimização futura comparar mesmas entradas, perfis, ambiente e variação entre rodadas |

Nenhuma etapa depende de copiar repositório de referência, instalar pacotes ou migrar arquitetura.

## Andamento em 18/12/2026 · cópia local do build 16

As referências de linha acima correspondem à auditoria. Os números de PR identificam etapas do plano. Nenhum PR foi publicado. A implementação ainda precisa de compilação no Xcode e validação nativa.

| Etapas | Mudança local | Falta validar |
|---|---|---|
| 01–02 | Confirmação das duas cópias, seleção limitada aos takes visíveis e nova conferência ao apagar | Diálogos e cancelamento em SwiftUI |
| 03–04, 19 | Confirmação antes de repetir envio incerto, resultado por lado e verificação manual de um vídeo recuperado. A entrega manual usa PhotoDelivery sem mover o original | Permissão de adição, recibos e restauração de MOV sintético no simulador |
| 05 | Índice inacessível bloqueia edição até nova leitura. Isolar JSON inválido antes de substituir e publicar alterações após escrita atômica | Proteção de arquivos do iOS |
| 06, 13–14 | Intervalo fixo para H e V, temporários por revisão, reposição do corte por parte e exigência de pista horizontal ao combinar | Player, exportação, duração e som reais da composição |
| 08–09, 11 | Falha antes do primeiro par ProRes bloqueia reinício em perfil inferior. O gravador confere a ampliação 4K no plano real de cada lado antes da primeira submissão. Retorno SDR automático só na prévia livre | Rotação durante o início, falha do segundo encoder e perda de sinal com pausa e fechamento |
| 17–18 | Manifesto de preferências locais e verificação das categorias no pacote. O simulador exige 14 casos explícitos na árvore de resultados | IPA e xcresult reais com Xcode |
| 07 parcial | Marcadores de imagem e áudio adicionados. Controles de mutação testados com FFmpeg e medição de PCM preparada no PR 16. Ver [ensaios de sincronismo](SINCRONISMO.md) | Compilar e executar a gravação no macOS com Metal e no simulador |

### Evidências locais desta etapa

- Antes da correção, três reproduções em Swift com dados sintéticos mostraram um take oculto ainda selecionado, alteração publicada sem gravação no disco e reinício em HD antes de confirmar o primeiro par ProRes.
- Swift 6.1.3 no WSL, sem mudar os alvos do produto. Passaram 12 testes TakeTests e a suíte completa de 88 casos em Debug e em Release. Os 12 fazem parte dos 88. O analisador sintático aceitou os fontes do app e dos testes. Não houve checagem de tipos com SDK iOS.
- Nove casos adicionais passaram em uma montagem temporária de trechos Swift com dados sintéticos, sem Combine ou proteção de arquivo iOS, com substitutos para Fotos, inspeção e exportação. Incluíram falha ao mover o índice, edição durante o corte e fechamento antecipado. Essa montagem não integra a suíte permanente.
- Oito pacotes sintéticos, dez resultados sintéticos do simulador e cinco saídas simuladas do XCTest tiveram as decisões esperadas. Passaram também a verificação de sintaxe Bash e `git diff --check`. Não houve acesso a vídeos pessoais ou dispositivos.

### Próxima validação nativa

Na raiz do AppCam-iOS, `python3 Scripts/test-recorder.py --prepare-only` reúne 16 fontes e dois arquivos de teste num pacote temporário, verifica o manifesto SwiftPM e analisa a sintaxe. A pasta é removida ao terminar. Em macOS com Metal, usar `python3 Scripts/test-recorder.py` para compilar e executar a bancada N. Confirmar os resultados por caso, incluindo as rajadas LT e HQ. Executar S e B separadamente como descrito acima. Um caso ausente, ignorado ou sem identificação não constitui evidência de aprovação.

Aguardar a bancada nativa para avançar no fechamento do áudio, retomada e apresentação do codec resolvido (10, 12, 15). No 16 falta exercitar o recorte PCM com CoreMedia. Continuam pendentes os ensaios físicos de pressão, duração contínua, quadros e sincronismo. Os limites térmicos e as configurações de codificação foram preservados.

### Ensaios adicionais de 18/12/2026

[Áudio e gravações longas](AUDIO-LONGO.md) reúne 128 comparações de áudio, testes de reversibilidade e pares sintéticos de até 10 minutos. Os 95 testes Swift passaram em Debug e Release no WSL. A proposta de preservar o áudio e verificar o AAC na exportação continua experimental. O gravador do app segue inalterado nesta etapa.

### Implementação local de 19/12/2026

[PCM e cópias AAC verificadas](PCM-AAC.md) substitui a proposta experimental de 18/12. Gravador, revisão e orçamento de espaço atualizados. A bancada de 30 e 60 minutos usa FFmpeg e um ensaio separado executa o medidor Swift de produção. A próxima validação é compilar com o SDK Apple e executar `python3 Scripts/test-recorder.py --levels`, seguida de testes em Fotos, compartilhamento, cancelamento e duração real no iPhone.
