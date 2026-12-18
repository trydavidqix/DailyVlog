# Verificação do MVP

> Registo histórico da versão 0.1.0. Consulta o [Daily Vlog 0.3.0](V0.3.0.md) e os [resultados da compilação 8](VALIDATION-0.3.md).


## Compilação e testes de 13 de dezembro de 2026

A [execução do GitHub Actions](IOS-BUILD.md) compilou e validou o IPA Release para iPhone. A suíte de Debug no simulador de iPhone 17 Pro, iOS 26.5, concluiu os 34 testes sem falhas nem casos ignorados. Os testes de câmara no iPhone 16 Pro continuam pendentes.

## Verificações anteriores em Windows

Execução local em Windows 11 x64 com Swift 6.1.3, modo de linguagem Swift 5. O compilador oficial foi extraído numa pasta temporária do projeto após validação da assinatura Apple. Não há dependências de terceiros para instalar na aplicação. O relatório estruturado da execução original permanece na cópia local do MVP.

| Verificação | Resultado | Âmbito |
| --- | --- | --- |
| `swift test` | 27 testes XCTest, zero falhas | Núcleo portável, Debug |
| `swift test -c release` | 27 testes XCTest, zero falhas | Mesmos testes com otimizações |
| Análise sintática Swift | 26 ficheiros aceites | Fontes da app, núcleo e testes. Sem resolução do SDK iOS |
| Projeto | Formato OpenStep lido pelo Foundation, XML do esquema válido | 21 fontes da app, 5 de testes e 3 recursos nas fases esperadas |
| `plutil -lint` | Aceite | Projeto, Info.plist e PrivacyInfo.xcprivacy |
| Recursos | Conferidos | Ícone RGB 1024 × 1024, motivos de acesso, blocos MIT e revisões |

No Windows, o Swift Package Manager não teve permissão para criar os atalhos simbólicos opcionais de Debug e Release. Os executáveis XCTest correram nas pastas de compilação específicas da plataforma e ambos os comandos terminaram com código zero. A biblioteca Swift Testing também anuncia zero casos próprios porque a suíte usa XCTest.

Os testes portáveis incluem seis casos de geometria, dez de captura, espaço e adaptação, cinco de ciclo de vida e relógio e seis de entrega com destinos simulados. Verificam o limite térmico em pré-visualização, o cálculo da reserva de disco para os dois MOV, a reserva dos dois buffers antes da escrita, recusa durante renderização, falha no primeiro ou segundo destino, bloqueio após assimetria, identidade dos pacotes de áudio e dos tempos e cancelamento de reinício automático. Estes testes não exercitam codificadores físicos.

## Reproduzir no Mac

Na pasta que contém o projeto, executar os testes portáveis com `swift test` e `swift test -c release`. Abrir `AppCam.xcodeproj`, selecionar **AppCam** e usar **Product → Test**. O esquema de testes isola a interface para evitar uma captura real durante o ensaio sintético.

Para reproduzir o IPA Release sem assinatura, executar o primeiro comando. Para ensaiar num simulador disponível localmente, usar o identificador devolvido pelo segundo comando.

```sh
bash Scripts/build-ipa.sh
xcrun simctl list devices available
xcodebuild -project AppCam.xcodeproj -scheme AppCam -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" test
```

Definir `SIMULATOR_UDID` antes do último comando. Um teste ignorado por falta de Metal fica pendente. Se o simulador não suportar dois escritores simultâneos, repetir com destino físico e assinatura configurada. O [ensaio audiovisual](../Tests/DeviceTests/PairRecorderTests.swift) cobre sete casos.

1. Janela PCM com limite móvel e retenção temporária.
2. Fila de som limitada quando o destino está ocupado.
3. Fecho sem vídeo.
4. Dois MOV a partir de uma origem de tempo não nula, 18 imagens com marca alternada, som de 440 Hz, releitura independente e comparação dos PTS.
5. Dois pacotes de áudio com sobreposição parcial de 48 amostras.
6. Quadrantes assimétricos em quatro orientações, com os dois recortes.
7. Segundo pedido de fecho enquanto o primeiro ainda está em curso.

## Protocolo para o iPhone pessoal

O alvo é o iPhone 16 Pro com A18 Pro. Confirmar no início de cada ensaio o modelo, versão, espaço, temperatura, estabilização e rota de áudio. Usar vídeo sem conteúdo privado. A Apple documenta a [execução no dispositivo](https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device).

| Ordem | Perfil | Primeiro ensaio | Prolongamento | Estado |
| --- | --- | --- | --- | --- |
| 1 | 1080p30 | 30 s, retrato e paisagem | 10 e 30 min | Pendente |
| 2 | 1080p60 | 30 s | 10 e 30 min | Pendente |
| 3 | 4K30 | 30 s | 10 e 30 min | Pendente |
| 4 | 4K60 | 30 s | 10 e 30 min | Pendente |

Avançar apenas para modos oferecidos pelo dispositivo. Anotar o perfil efetivo de **cada parte**. Uma redução automática mostra que o perfil superior não foi sustentado nessa tentativa.

- Gravar uma carta assimétrica com quatro cantos e um contador visível na interseção dos recortes. Produzir um sinal visual e sonoro comum no início, a meio e no fim. Repetir com estabilização ligada.
- Ler os dois ficheiros independentemente. Confirmar resolução exata, orientação, pré-visualização, pista de áudio audível em cada ficheiro, cadência, sequência de tempos e coincidência dos marcadores. Confirmar qual o recorte ampliado em 4K.
- Testar o foco nos cantos e centro, zoom, exposição, foco manual, parar e voltar a gravar, bloquear o ecrã, interromper áudio, mudar microfone e regressar à app. Repetir com permissão de Fotos recusada. Os originais devem permanecer na biblioteca.
- Testar sobrecarga com ferramentas do Xcode quando disponíveis. Verificar que o perfil nunca sobe automaticamente, uma paragem durante a adaptação cancela o reinício e o resultado parcial preserva o lado legível. Não aquecer deliberadamente o dispositivo nem esgotar o armazenamento pessoal.
- Medir CPU, GPU, memória, temperatura e filas com Instruments. Para uma tomada normal, propor como critério zero perdas ou assimetrias, sem descontinuidades, dois MOV legíveis e diferença de início, fim e áudio/vídeo até um frame. Não considerar equivalente um par que omitiu as mesmas imagens em ambos os lados.

Registar data, revisão, modelo, iOS, versão Xcode, perfil pedido e efetivo, tamanho da fonte, duração, FPS, perdas, diferença temporal, número de partes e resultado. O relatório automático da aplicação abre as pistas e a primeira amostra. A inspeção dos marcadores ao longo da gravação permanece necessária.
