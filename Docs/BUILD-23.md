# Daily Vlog 0.3.0 — build 23

## Perfis de gravação

Cada abertura após encerrar o app começa com as duas saídas em 1080p30 SDR. Enquanto a sessão permanece aberta, o app respeita as mudanças manuais e os limites de temperatura e hardware. Ao entrar em Frente + atrás, a solicitação inicial também é 1080p30.

Toque no formato no topo da câmera, escolha um perfil em **Gravação rápida** e toque em **Aplicar**. A lista inclui 1080p60 e 4K + 1080p a 30 fps conforme disponibilidade. O atalho de 4K prioriza o enquadramento alinhado com o aparelho. Os ajustes individuais continuam disponíveis. O app guarda o último perfil manual de câmera única como atalho quando ele difere dos perfis rápidos e continua disponível.

Quando um recorte exige ampliação para gerar 4K, o aviso **Ampliar para 4K?** identifica a saída afetada. É possível voltar para 1080p30, cancelar ou autorizar a ampliação. A verificação do primeiro quadro continua ativa.

## Prévia

- Os monitores Metal recebem uma notificação conjunta quando chega um novo par. Se a interface atrasar, o app mantém o par mais recente e só um pedido de atualização pendente.
- A seleção dos quadros para o visor usa o tempo de captura da câmera primária depois de alinhar o par. Uma fonte de 60 fps pode alimentar uma prévia de 30 fps sem mudar a cadência dos arquivos.
- A escala da prévia HD permanece igual ao iniciar a gravação sob a mesma carga. A estabilização prioriza baixa latência nos perfis SDR comuns compatíveis. O modo padrão é a alternativa em HD quando disponível.
- Com o argumento de diagnóstico `-AppCamPreviewProbe`, o app registra em `tmp/monitor23-*.json` os intervalos entre apresentações do Metal. Os contadores de espera e gravação são separados, com um relatório por tomada, parte e visor. A medição exclui o tempo pausado. Não inclui imagem ou áudio.

## Verificação no aparelho

Antes da instalação, o Mac verificou um backup de 126 arquivos, incluindo 82 MOV. A cópia incremental reaproveitou os vídeos sem alteração, conferindo os hashes anteriores.

Os 125 testes do núcleo e os 35 do gravador passaram no Mac. O teste de atualização do visor publicou 90 quadros antes de liberar a interface e confirmou uma única notificação, com acesso ao último quadro e sem avisar o monitor removido.

O build Release arm64 foi assinado e instalado sobre o 22. Os 126 arquivos em Documents mantiveram nome, tamanho e data de modificação. Após a abertura, os 82 MOV permaneciam no aparelho. O processo aberto corresponde ao aplicativo instalado. Nenhum teste automatizado iniciou gravação no iPhone.

No iPhone 16 Pro, a interface abriu em 1080p a 30 fps. No Duplo, a prévia exibiu 438 quadros por visor em 14,698 s entre a primeira e a última apresentação, com média de 29,73 fps. A mediana dos 180 primeiros intervalos foi 33,34 ms. Cada visor teve dois intervalos acima de 50,5 ms. O terceiro intervalo foi de 166,69 ms, o único acima de 100,5 ms. Após os primeiros 15 intervalos, a média foi 29,85 fps. Ainda há uma pausa perceptível na abertura. Esses dados não verificam a prévia de Frente + atrás, uma gravação em andamento ou os demais perfis no build 23.

## Duas tomadas físicas de 20/12/2026

| Modo | Duração | Quadros por saída | Intervalo máximo | Maior diferença A/V nas extremidades | Pico |
|---|---:|---:|---:|---:|---:|
| Duplo, principal | 9,967 s | 299 | 33,366 ms | 0,016 ms | −30,11 dBFS |
| Principal + frontal | 9,601 s | 288 | 33,367 ms | 0,867 ms | −26,07 dBFS |

O FFprobe confirmou H.264 a 30 fps, com um vídeo 1920×1080 e outro 1080×1920 por tomada. Os 1.174 quadros decodificados com FFmpeg e comparados em luminância reduzida não apresentaram repetições consecutivas exatas nem bordas pretas persistentes. Sem lacunas nos tempos de apresentação. Os recibos registraram zero perdas de câmera, rejeições, erros de compressão ou interrupções.

O PCM de 48 kHz foi idêntico byte a byte entre os arquivos de cada par. Sem lacunas nem saturação. Na segunda tomada o primeiro quadro da traseira veio 0,867 ms após o início do áudio. A diferença ao final foi de 0,004 ms. O teste mede os tempos das faixas e não verifica sincronismo labial.

O processo encontrado era diferente do iniciado com diagnóstico. Apenas dois relatórios de espera estavam disponíveis, anteriores às tomadas. Não havia relatórios de apresentação do Metal para essas gravações. A fluidez do visor durante a gravação permanece sem confirmação. No build 23, a medição só é ativada na inicialização com `-AppCamPreviewProbe` e precisa continuar no mesmo processo.

O catálogo do Fotos acessível via USB mostrou os quatro vídeos novos e nenhuma gravação de tela no intervalo das duas tomadas. Na conferência posterior à instalação, os 82 vídeos antigos estavam no app. Já na leitura das novas tomadas, apenas os quatro novos estavam na biblioteca interna. Quatro tamanhos de arquivo antigos coincidiram com vídeos do catálogo do Fotos, o que não comprova identidade. O backup no Mac mantém os 82 MOV com os tamanhos registrados. A causa da mudança no inventário é desconhecida. Nenhum arquivo foi restaurado ou removido no aparelho durante a conferência.
