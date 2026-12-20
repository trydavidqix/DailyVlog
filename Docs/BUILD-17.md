# Daily Vlog 0.3.0 — build 17

## Câmera

- **Duplo** mostra dois enquadramentos da mesma câmera. **Frente + atrás** usa duas câmeras nos dispositivos compatíveis.
- O botão ao lado de Ajustes alterna entre a janela flutuante e a tela dividida. As setas invertem a posição das câmeras. Essas mudanças afetam somente a prévia. O app guarda a preferência de layout da frontal.
- Para ver as bordas dos dois arquivos, use tela dividida e ative **Mostrar quadros inteiros**. A prévia que preenche a tela pode cortar bordas.
- O controle de formato abre [Calibrar 1080p](auditoria/CALIBRACAO-IPHONE.md). Ainda é preciso medir o desempenho em cada combinação de câmeras e FPS.

## Manutenção

O núcleo importa CoreGraphics quando disponível. A biblioteca separa a lista, as ações e os avisos para facilitar a compilação. Se a releitura da biblioteca falhar após uma exclusão solicitada pelo usuário, o app informa o erro antes de atualizar os projetos.

O teste isolado de gravação exige macOS 15 pelas APIs de VideoToolbox. Esse requisito vale apenas para o ensaio no Mac.

## Exportação de áudio

No ensaio de 32 quadros a 30 FPS, cada original continha 51.200 amostras a 48 kHz. A transferência do AAC de M4A para MOV reduzia a duração da faixa em 2.112 amostras (44 ms). A verificação impediu a entrega da cópia incompleta.

O arquivo temporário agora usa MOV desde a codificação AAC. O mesmo teste no Mac confirmou 51.200 amostras em cada cópia final, com os marcadores alinhados e nenhuma amostra no limite. O áudio original continua em PCM. Esse ensaio sintético não mede o microfone nem a temperatura do iPhone.

## Instalação de 20/12/2026

Xcode 26.3 e macOS 15.7.9. Passaram 118 testes do núcleo e 32 da suíte de gravação. O pacote Release arm64 passou na verificação de assinatura. O perfil Apple Development é válido até 27/12/2026 às 11h57 UTC.

O devicectl confirmou a atualização de dev.appcam.ios por USB no iPhone 16 Pro com iOS 27.2.1 e o processo em execução após a abertura. O backup no Mac contém 108 arquivos e 29.382.683.037 bytes. O manifesto SHA-256 do backup coincide com o anterior. Depois da atualização, o inventário de nomes, tamanhos e datas coincidiu nos 108 arquivos. Após a abertura, os 70 MOV permaneciam inalterados por esses critérios. Não houve nova leitura integral dos vídeos no iPhone para comparar hashes.

Ainda faltam testar os controles no aparelho e executar a calibração física em 1080p30 e 1080p60.
