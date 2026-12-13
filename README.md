# AppCam para iPhone

**Versão 0.2.0, build 7.** Duas saídas independentes em 16:9 e 9:16. Usa uma objetiva, duas traseiras ou um par de câmaras frontal e traseira quando o iPhone admite essa combinação. A interface SwiftUI mostra os dois cortes lado a lado ou sobrepostos. Sem anúncios, compras internas, marcas de água ou telemetria.

A atualização usa o mesmo identificador `dev.appcam.ios` e mantém a biblioteca da 0.1.0. Instala por cima da aplicação com a mesma equipa pessoal. **Não desinstales a versão anterior** para atualizar. Consulta o [registo da primeira compilação](Docs/IOS-BUILD.md) e as [alterações da 0.2.0](Docs/V0.2.0.md).

## Compilação manual com GitHub Actions

O [workflow iOS](.github/workflows/ios.yml) só aceita pedidos manuais na branch `main` do repositório privado. Antes de cada execução, consultar a [cota da conta](https://github.com/settings/billing) para computação e armazenamento. O parâmetro `quota_confirmed` regista essa confirmação. O workflow não lê dados de faturação nem altera orçamentos.

O job usa um Mac padrão durante até 12 minutos e seleciona Xcode 26.6 quando disponível. A opção `build-and-test` cria o IPA em Release para iPhone ARM64 e guarda o artefacto privado antes de iniciar os testes. Para repetir apenas uma etapa, escolher `build` ou `test`. A retenção é de um dia. Os [limites do plano](https://docs.github.com/en/billing/concepts/product-billing/github-actions) são partilhados com outros projetos da conta.

O artefacto contém `AppCam-unsigned.ipa`, o respetivo SHA-256 e `Build.txt` com a revisão e o SDK. Para verificar a cópia descarregada, executar `python3 Scripts/verify-ipa.py CAMINHO_DO_IPA` na mesma revisão e comparar a impressão com o ficheiro de soma. O IPA precisa de assinatura e de um perfil de aprovisionamento compatível antes de poder ser instalado. Os testes usam um simulador disponível no Mac. A gravação física exige validação no iPhone.

## Abrir e executar

1. Num Mac com Xcode compatível com o iOS instalado no iPhone, abrir [AppCam.xcodeproj](AppCam.xcodeproj). O `Package.swift` serve apenas para testar o núcleo independente.
2. Escolher o esquema **AppCam**. Em **Signing & Capabilities** selecionar a equipa da conta Apple e ajustar `dev.appcam.ios` caso seja necessário um identificador exclusivo. Manter a assinatura automática.
3. Selecionar o iPhone como destino, confirmar a confiança no Mac e ativar o modo de programador se solicitado. Executar com **Run**. Não são necessários CocoaPods, pacotes externos ou geração de projeto.
4. Autorizar câmara e microfone. Autorizar a adição a Fotos se pretenderes guardar as duas saídas automaticamente. As permissões recusadas podem ser alteradas nas Definições do iPhone. A ligação ao Apple Devices em Windows não executa o fluxo de compilação e assinatura do Xcode.

Ver [execução da app com Xcode](https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device). O mínimo escolhido é iOS 17, com Swift 5 e uma câmara traseira compatível com Metal. O alvo de ensaio é o iPhone 16 Pro com A18 Pro indicado pelo utilizador.

## Utilização

1. Escolhe **Foto** ou **Vídeo** junto do obturador. No seletor de câmaras, escolhe a objetiva ou um par. Num par, a primeira alimenta H e a segunda V. O menu dos visores alterna entre ecrã dividido e imagem sobre imagem.
2. Toca em **H / V**. Define resolução, cadência e qualidade. Para começar, experimenta 4K horizontal e 1080p vertical a 30 FPS com o telefone deitado. Em PAL, 25 e 50 FPS dependem das câmaras selecionadas. O símbolo de expansão identifica a saída ampliada.
3. Toca no visor para focar. Os ajustes manuais de exposição, ISO, obturador, foco e balanço de brancos afetam a objetiva principal. **2× S** assinala o recorte de resolução nativa declarado pelo formato. **2× D** significa zoom digital. O 2× utiliza a principal.
4. Em vídeo, espera pela imagem e pelo microfone. O contador inicia após a primeira imagem e áudio aceites. A orientação fica fixa durante a tomada. Em fotografia, o botão branco guarda dois JPEG do mesmo instante da sessão.
5. A biblioteca contém os originais em `Documents/Captures/` e `Documents/Photos/`. As duas cópias seguem automaticamente para Fotos quando permitido. Se falhar, usa a biblioteca para recuperar ou partilhar cada ficheiro.

## Qualidade e limites

| Saída | Até 30 FPS | 50 ou 60 FPS | Codec normal |
| --- | ---: | ---: | --- |
| 1080p | 12 Mb/s | 22 Mb/s | H.264 |
| 4K | 38 Mb/s | 60 Mb/s | HEVC |

Em SDR a 60 FPS com pelo menos uma saída 4K, o VideoToolbox exige aceleração por hardware. O modo normal usa HEVC ou H.264 conforme a medição do par neste iPhone e nesta compilação. Na ausência de calibração usa HEVC. Os MOV recebem as amostras comprimidas. Nas restantes configurações, o AVAssetWriter trata a compressão. Apple Log requer sinal de 10 bits, usa HEVC Main10 e a biblioteca avisa quando não consegue confirmar a etiqueta de curva na pista.

A opção **60 FPS · vertical ProRes LT** só aparece na traseira principal após duas medições de capacidade aprovadas. Mantém H em 4K HEVC e usa V em 1080p ProRes 422 LT. Estima cerca de 2 GB por minuto na app e até outros 2 GB em Fotos. O perfil é opcional. Se a carga subir, a aplicação tenta primeiro o perfil misto a 50 FPS.

Alta multiplica o débito alvo por 1,35. Eco reduz o débito para dois terços e limita a atualização do visor. As cadências independentes usam divisores inteiros de uma frequência de captura comum. As combinações exatas são 24/24, 25/25, 30/30, 50/50, 60/60, 25/50, 50/25, 30/60 e 60/30 quando disponíveis.

Uma fonte 3840 × 2160 na horizontal cobre um ficheiro horizontal 4K e outro vertical 1080p. A mesma imagem fornece apenas cerca de 1215 × 2160 píxeis de detalhe para um ficheiro vertical 4K. Se rodares o telefone, trocam-se os papéis dos dois enquadramentos. Estabilização e zoom também influenciam o recorte.

A captura contínua depende das condições do dispositivo. Em sobrecarga, a aplicação reduz o perfil, fecha o par e abre outra parte, com uma possível pausa. Pressão crítica, falta de espaço ou perda do microfone podem interromper a tomada. A relação de aspeto dos ficheiros mantém-se em qualquer disposição do visor.

## Validação

Usa `swift test` para o núcleo e `bash Scripts/test-simulator.sh` para os testes iOS num Mac com Xcode. O [protocolo específico da 0.2.0](Docs/V0.2.0.md) distingue a execução física da verificação com imagens e áudio sintéticos. Consulta a [proveniência](Docs/PROVENANCE.md) e as [licenças](Resources/ThirdPartyNotices.txt).
