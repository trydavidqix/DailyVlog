# Daily Vlog 0.3.0 — build 12

As duas tomadas anteriores usaram sensor 3840 × 2160 e saídas 1080p30 H.264. Os recibos do build 11 registram apenas o perfil efetivo. Não permitem distinguir entre fechamento do rascunho, reinício, falha de configuração e redução automática.

## Escolha de vídeo

- A tela exige Aplicar ou Cancelar quando há mudanças. Aplicar guarda o perfil solicitado no UserDefaults, separado do perfil ativo. O build 11 não gravava essa preferência. A primeira seleção precisa ser feita no build 12.
- Se o hardware, a temperatura ou uma falha impedirem o ProRes escolhido, a prévia pode continuar em outro perfil. A interface e a fila de captura bloqueiam o início até restaurar o perfil ou confirmar outra escolha nas saídas.
- A proteção térmica durante uma tomada continua podendo iniciar outra parte mais leve. Essa adaptação não substitui a preferência salva.

## Verificação

No Mac, 71 testes SwiftPM e 27 testes audiovisuais nativos passaram. Incluem leitura em nova instância de preferências, troca explícita de volta para HD e bloqueio de perfis divergentes.

No iPhone, selecionar ProRes 422 HQ · 4K e tocar em Aplicar. Reabrir o app e conferir o perfil. Gravar 20 s com uma palma visível. Verificar apch nos dois MOV, horizontal 3840 × 2160, vertical 1080 × 1920, cadência de 30 fps desde o primeiro quadro e áudio sincronizado. Teste físico pendente.

Instalado via USB sobre o 11, mesmos direitos e identificador. Backup no Mac. Os 87 arquivos (56 MOV) mantiveram caminhos, tamanhos e datas após a instalação. A tela bloqueada impediu a abertura remota. Perfil válido até 20/12/2026 às 19h37 UTC. SHA-256 do IPA assinado d74cc4f4960508fba2ade43713cb1d4584861973e9d490e440117256d7e36b99.
