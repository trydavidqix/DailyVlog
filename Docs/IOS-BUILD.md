# Daily Vlog · Compilação iOS

## Versão 0.3.0 · Build 9

A compilação local usa Xcode 26.3 e o SDK 26.2. Abre `AppCam.xcodeproj` no Mac e confirma o esquema `AppCam`. O identificador `dev.appcam.ios` e a equipa de assinatura têm de coincidir com a instalação existente. A atualização é feita diretamente sobre a versão instalada. Não desinstales a app para corrigir uma assinatura.

```bash
swift test
bash Scripts/test-simulator.sh
bash Scripts/build-ipa.sh
```

O último comando cria uma pasta temporária e imprime o caminho do IPA Release sem assinatura. O [validador](../Scripts/verify-ipa.py) verifica a estrutura, a plataforma iOS, a arquitetura arm64, o nome, o ícone, as licenças e o manifesto de privacidade. Confirma também o SHA-256 após cada transferência. Para evitar substituir artefactos, usa uma pasta `RUNNER_TEMP` nova em cada compilação.

No Mac, assina uma cópia com a identidade Apple Development do Porta-chaves e um perfil compatível com o iPhone. Confirma os direitos, a validade e a integridade com `codesign --verify --deep --strict`. Guarda a assinatura e os registos identificáveis apenas no Mac. A [validação atual](VALIDATION-0.3.md) distingue a compilação, a instalação e os ensaios físicos.

## Histórico · 13 de dezembro de 2026

## IPA para iPhone

A [primeira execução manual](https://github.com/trydavidqix/DailyVlog/actions/runs/49125191090) compilou a [revisão 582ee90](https://github.com/trydavidqix/DailyVlog/commit/582ee9058fcac8a8150c82c19e230c8aaa6dfb0b) em Release. O ficheiro está guardado localmente em `Builds/AppCam-unsigned.ipa`, ao lado da pasta do projeto. Requer assinatura e um perfil de aprovisionamento compatível para instalação. Não foram usados certificados nem foi efetuada instalação.

| Campo | Resultado |
| --- | --- |
| Versão | 0.1.0, compilação 1 |
| Identificador | `dev.appcam.ios` |
| Compilador | Xcode 26.6 (17F113), SDK iPhoneOS 26.5 |
| Destino | iPhone, iOS 17.0 ou posterior, arm64, Metal |
| Tamanho | 581 469 bytes |
| SHA-256 do IPA | `fe268fbee67ee5704eedadc2187e1064e3bbb099f6e859d3485af4b2fbd5047f` |
| Artefacto privado | `16679844945`, retenção de um dia |
| SHA-256 do ZIP do GitHub | `3b4791ad9cc830dbe4c0ece5e0a8ebe32cf6ff6e3e66f8212ce44fb65352ca06` |

O Mac confirmou a arquitetura com `lipo` e a plataforma com `vtool`. O [validador](../Scripts/verify-ipa.py) confirmou no Mac e no Windows que `Payload/AppCam.app/AppCam` é um Mach-O executável arm64 para iOS. O pacote contém os recursos, o manifesto de privacidade e os avisos de licença. Não contém assinatura, diretório `_CodeSignature` ou perfil incorporado. No Windows, a soma do ZIP coincidiu com o valor fornecido pelo GitHub e a do IPA coincidiu com a calculada no Mac.

## Simulador

O Xcode executou a suíte de Debug num iPhone 17 Pro simulado, arm64, iOS 26.5 (23F77). O resumo de `xcresulttool` regista 34 aprovações, zero falhas, zero casos ignorados e zero falhas esperadas. Foram abrangidos os 27 testes do núcleo e os [sete casos audiovisuais](VALIDATION.md#reproduzir-no-mac).

O ensaio com dois MOV usou uma sequência sintética de 18 imagens com marca alternada e um sinal de 440 Hz. Os testes verificaram dimensões, tempos de apresentação, descodificação independente e a presença de áudio. O ensaio usa uma origem temporal diferente de zero e um ritmo de entrega controlado. Não mede a capacidade de manter 30 ou 60 FPS em captura contínua.

Não houve erros de compilação. O Xcode avisou sobre duas capturas de `PairRecorder` em closures `@Sendable` nos testes, a seleção do destino arm64 entre duas arquiteturas e bibliotecas do XCTest que já estavam assinadas. Esses avisos referem-se ao simulador. A inspeção do IPA de dispositivo confirmou que não leva o XCTest nem assinatura. A migração dos testes para concorrência estrita do Swift 6 fica pendente.

## Recursos e evidências

Uma execução manual no runner padrão `macos-26`, com macOS 26.7.3, bastou para a compilação, a entrega e os testes. O job durou 157 segundos. A [tarifa do GitHub](https://docs.github.com/en/billing/reference/actions-runner-pricing) de US$ 0,062 por minuto, com arredondamento por job, dá uma estimativa de US$ 0,186 da franquia incluída, frente ao limite de US$ 0,744 para 12 minutos. A estimativa não é uma leitura do extrato de faturação.

Os ficheiros locais de apoio permanecem em `Builds/` após a expiração do artefacto no GitHub.

- `AppCam-unsigned.ipa.sha256` permite conferir a cópia local.
- `Build-49125191090-1.txt` identifica a revisão, o Xcode, a plataforma e a versão mínima.
- `AppCam-simulator-49125191090.json` guarda o resumo do Xcode sem o identificador do simulador.
- `AppCam-build-status.json` reúne os resultados, a duração do job e os limites das verificações.

## Por validar no iPhone 16 Pro

Seguir o [protocolo físico](VALIDATION.md#protocolo-para-o-iphone-pessoal) após autorização para assinatura e instalação. Começar por 1080p30. Validar a imagem da câmara, o microfone, o sincronismo em gravações longas, a orientação, o foco, a estabilização, a gestão térmica e a sustentação de cada perfil antes de considerar 4K60 utilizável.
