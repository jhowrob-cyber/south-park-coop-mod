# Como o mod funciona

Cada PC roda o seu próprio jogo. O mod lê o que acontece em um e repete no outro.

## Os arquivos

| Arquivo | O que faz |
|---|---|
| `mod/GhostSync.ps1` | O mod de verdade: lê e escreve na memória do jogo e conversa com o outro PC |
| `mod/Launcher.ps1` | A janela. Não mexe no jogo; só liga e desliga o `GhostSync.ps1` |
| `mod/GHOST-SYNC.bat` | Abre o mod sem o launcher, para ver mensagens de erro |
| `codigo-exe/ModoCoop.cs` | O código do `MODO-COOP.exe`, que só abre o `Launcher.ps1` |
| `codigo-exe/COMPILAR-EXE.bat` | Gera o `MODO-COOP.exe` no seu PC, com o compilador que já vem no Windows |

## O que ele faz no jogo

1. Acha o processo do jogo e o seu personagem na memória.
2. Lê posição, golpes, lutas, missões e outros estados, e manda para o seu amigo.
3. Com o que chega, move o Butters e pede ações ao próprio jogo: atacar, abrir garagem, andar até um ponto.
4. Para pedir essas ações, coloca pequenos desvios no código do jogo **que está na memória**. Antes de colocar, confere se o código é o esperado. Se não for, aquela parte não liga.
5. Ao parar, tira os desvios.

Os arquivos do jogo no disco não são alterados.

## O que ele faz na rede

- Usa UDP, porta 47777, direto entre os dois PCs.
- Ignora pacotes que não vêm do IP que você digitou.
- **Os pacotes não têm senha nem criptografia própria.** Por isso, use em uma rede privada, como a do Radmin, e não abra essa porta para a internet.

## O que ele grava no seu PC

Tudo fica na pasta do mod:

- `saves-copias`: cópias dos seus saves
- `launcher.json`: o último IP que você digitou e a escolha HOST ou CONVIDADO
- `LOGS-*.zip` e arquivos `.txt`: registros da partida, com o IP do seu amigo
