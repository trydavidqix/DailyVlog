# AppCam para iPhone

MVP nativo em SwiftUI, AVFoundation, Core Image e Metal. Uma câmara traseira alimenta dois vídeos MOV independentes, um horizontal 16:9 e um vertical 9:16. A gravação usa o microfone do iPhone nos dois ficheiros. Não há rede, publicidade, compras, telemetria nem marcas-d'água.

**AppCam 0.1.0** — [IPA Release para iPhone ARM64 compilado e verificado](Docs/IOS-BUILD.md). Os 34 testes passaram no simulador de iPhone 17 Pro com iOS 26.5. O IPA está sem assinatura. A instalação e os [ensaios físicos no iPhone 16 Pro](Docs/VALIDATION.md#protocolo-para-o-iphone-pessoal) continuam pendentes.

## Compilação manual com GitHub Actions

O [workflow iOS](.github/workflows/ios.yml) só aceita pedidos manuais na branch `main` do repositório privado. Antes de cada execução, consultar a [cota da conta](https://github.com/settings/billing) para computação e armazenamento. O parâmetro `quota_confirmed` regista essa confirmação. O workflow não lê dados de faturação nem altera orçamentos.

O job usa um Mac padrão durante até 12 minutos e seleciona Xcode 26.6 quando disponível. A opção `build-and-test` cria o IPA em Release para iPhone ARM64 e guarda o artefacto privado antes de iniciar os testes. Para repetir apenas uma etapa, escolher `build` ou `test`. A retenção é de um dia. Os [limites do plano](https://docs.github.com/en/billing/concepts/product-billing/github-actions) são partilhados com outros projetos da conta.

O artefacto contém `AppCam-unsigned.ipa`, o respetivo SHA-256 e `Build.txt` com a revisão e o SDK. Para verificar a cópia descarregada, executar `python3 Scripts/verify-ipa.py CAMINHO_DO_IPA` na mesma revisão e comparar a impressão com o ficheiro de soma. O IPA precisa de assinatura e de um perfil de aprovisionamento compatível antes de poder ser instalado. Os testes usam um simulador disponível no Mac. A gravação física exige validação no iPhone.

## Abrir e executar

1. Num Mac com Xcode compatível com o iOS instalado no iPhone, abrir [AppCam.xcodeproj](AppCam.xcodeproj). O `Package.swift` serve apenas para testar o núcleo independente.
2. Escolher o esquema **AppCam**. Em **Signing & Capabilities** selecionar a equipa da conta Apple e ajustar `dev.appcam.ios` caso seja necessário um identificador exclusivo. Manter a assinatura automática.
3. Selecionar o iPhone como destino, confirmar a confiança no Mac e ativar o modo de programador se solicitado. Executar com **Run**. Não são necessários CocoaPods, pacotes externos ou geração de projeto.
4. Autorizar câmara e microfone. O acesso para adicionar a Fotos só é pedido ao exportar. A ligação ao Apple Devices em Windows não executa o fluxo de compilação e assinatura do Xcode.

Ver [execução da app com Xcode](https://developer.apple.com/documentation/xcode/running-your-app-in-simulator-or-on-a-device). O mínimo escolhido é iOS 17, com Swift 5 e uma câmara traseira compatível com Metal. O alvo de ensaio é o iPhone 16 Pro com A18 Pro indicado pelo utilizador.

## Primeira tomada

- Começar em **1080p · 30**. Confirmar as duas imagens e o microfone. Tocar num ponto de qualquer imagem para focar e ajustar a exposição. Usar dois dedos para zoom ou abrir **Ajustar** para zoom, EV e foco manual quando disponível.
- O ícone da mão solicita estabilização padrão. A cor verde indica o estado ativo comunicado pela ligação. A orientação é fixada no início de cada tomada. Os indicadores, texto e molduras só aparecem na interface.
- Tocar no círculo vermelho. **A gravar** aparece depois da primeira imagem e som aceites pelos dois destinos. Tocar no quadrado para parar e aguardar a verificação.
- Abrir **Vídeos**. Cada vídeo pode ser reproduzido, partilhado ou copiado para Fotos separadamente. A biblioteca local usa `Documents/Captures/`. Os nomes contêm a tomada, o número da parte e o sufixo `_H.mov` ou `_V.mov`. Guardar cópias antes de desinstalar a app.
- Tocar em **AppCam** para consultar as capacidades, o espaço, a pressão e as licenças.

## Qualidade e limites

| Perfil de saída | Horizontal | Vertical | Codec | Débito alvo por vídeo |
| --- | --- | --- | --- | ---: |
| 1080p30 inicial | 1920 × 1080 | 1080 × 1920 | H.264 | 12 Mb/s |
| 1080p60 | 1920 × 1080 | 1080 × 1920 | H.264 | 22 Mb/s |
| 4K30 | 3840 × 2160 | 2160 × 3840 | HEVC | 38 Mb/s |
| 4K60 | 3840 × 2160 | 2160 × 3840 | HEVC | 60 Mb/s |
| 1080p30 Eco | 1920 × 1080 | 1080 × 1920 | H.264 | 8 Mb/s |

Os perfis elegíveis dependem do formato da lente, da cadência e das definições aceites para MOV. As [especificações do iPhone 16 Pro](https://support.apple.com/en-us/121031) não demonstram o desempenho de dois codificadores simultâneos. A aplicação mede a cadência dos pares e as perdas durante a tomada.

**Detalhe real** — Uma entrada 3840 × 2160 permite dois recortes Full HD sem ampliação geométrica a 1×. Para dois ficheiros 4K a mesma entrada exige ampliar um dos recortes. Com o telefone deitado, o vertical parte de cerca de 1215 × 2160 píxeis. A app assinala a saída ampliada. Estabilização, zoom e processamento do sensor também podem reduzir detalhe.

**Redução automática** — Uma sobrecarga persistente baixa o perfil sem subir a cadência. A pressão térmica elevada privilegia o modo Eco. Cada mudança fecha o par e abre outra parte da mesma tomada. Pode haver uma pausa entre partes. Pressão crítica, espaço insuficiente, falha do microfone ou interrupção podem terminar a gravação. Os originais recuperáveis são preservados.

Mais detalhes em [arquitetura e alterações](Docs/IMPLEMENTATION.md), [origem do código](Docs/PROVENANCE.md) e [avisos de licença](Resources/ThirdPartyNotices.txt).
