# Daily Vlog 0.3.0 — build 20

## Prévia preta no iPhone 16 Pro

Em 20/12/2026, o build 17 exibia controles e visores pretos com a câmera ativa. Mudar a apresentação da prévia no 18 não resolveu. Uma compilação de diagnóstico do 19 falhou ao abrir por falta de uma biblioteca de depuração. A versão corrigida mediu luminância uniforme em 16 no plano Y de vídeo de 8 bits, antes do recorte, inclusive com frontal e traseira. A Câmera da Apple também exibiu uma prévia preta. A imagem voltou antes da instalação do 20. A causa não foi isolada.

## Comportamento

O build 20 usa o visor Metal original. Quando a análise de luz da câmera principal detecta preto contínuo por pelo menos dois segundos e três leituras, oferece reiniciar a sessão. O aviso some ao detectar luz. A análise pode ficar suspensa sob pressão térmica. O botão só funciona em espera e mantém o perfil atual. O app não reinicia uma gravação. Os contadores de diagnóstico temporários foram removidos.

## Validação

Passaram 119 testes de núcleo no Mac, incluindo intervalo entre amostras e recuperação da luz. Instalação por cima da versão anterior e abertura confirmadas por USB. Os 108 arquivos mantiveram nomes, tamanhos e datas após a atualização. Após abrir, os 70 MOV ainda coincidiam nesses critérios.

No modo Duplo, leituras sucessivas da tela do iPhone mostraram imagem variável nos dois enquadramentos. O serviço de controle remoto recusou a troca para Frente + atrás com a câmera em uso. Ainda falta validar esse modo, o botão de recuperação diante de nova ocorrência e uma gravação real no build 20.
