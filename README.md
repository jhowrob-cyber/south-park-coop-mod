# South Park: The Stick of Truth - Modo COOP

Mod de fã para jogar *South Park: The Stick of Truth* em dupla, cada um no seu PC.
O seu amigo aparece no seu jogo como o **Butters**, andando, atacando e lutando com você.

> **Versão de teste (1.6.59).** Dá para jogar junto, mas o jogo inteiro ainda não foi testado.
> As missões do padre, do Tweek e do Token foram testadas em dois PCs. As outras foram liberadas agora e **só passaram em simulação**: alguma pode travar.
> Faça uma cópia dos seus saves antes de usar.

*English: fan-made two-player co-op mod for South Park: The Stick of Truth (PC/Steam). Work in progress. The launcher and the guides are in Portuguese.*

![Quanto do co-op está pronto](imagens/progresso.svg)

## O que já funciona

| Parte | Pronto | Funciona | Ainda falta |
|---|---:|---|---|
| Ver o amigo andando | 75% | Ele anda e corre como o Butters | Alguns pulos de posição |
| Golpes, peido e arco | 75% | Aparecem nos dois PCs | A flecha saindo do arco |
| Objetos quebrados | 75% | Quebrou em um, quebra no outro | Demora se o outro jogo está em segundo plano |
| Garagens e portões | 75% | Abrir garagem | Testar portões e fechar garagem |
| Batalha em dupla | 75% | Mesma luta, mesma vida, um de cada vez | Cura no meio da luta e outras lutas |
| NPCs parados | 75% | Mãe do Cartman e moradores da rua iguais | TVs e outros detalhes das casas |
| NPCs que andam | 75% | Mesmas pessoas e mesmos inimigos na rua | 2 a 3 segundos de diferença |
| Missões | 50% | Padre, Tweek e Token, testadas em dois PCs | Testar as outras, que já são copiadas |
| Cenas | 50% | A cena que abre uma luta | As outras cenas |
| Ratos e barreiras | 25% | Iguais quando o save é o mesmo | Continuar iguais quando a missão avança |

As porcentagens são uma estimativa nossa, de 26/12/2026.

**Cada um pega os seus itens:** baús, gavetas e itens comuns não são sincronizados. Foi uma escolha.
Chaves, itens de missão e golpes de mapa do HOST vão para o CONVIDADO, para ninguém ficar preso.

**Cada um dorme no seu jogo:** com os dois em dias diferentes da história, o mod avisa e não copia as missões.

## Como instalar

O passo a passo está em **[INSTALAR.md](INSTALAR.md)**. Em resumo, os dois precisam de:

- Windows e o jogo na versão da Steam
- [Radmin VPN](https://www.radmin-vpn.com/), para um PC enxergar o outro
- a mesma versão do mod e o **mesmo save**

## O código é aberto

Você não precisa confiar na gente: tudo o que o mod faz está nesta página para ler.

- **O que ele mexe:** lê e escreve na memória do jogo, só enquanto está ligado. Ao parar, devolve o código do jogo ao normal.
- **Os arquivos do jogo não são alterados.**
- **Rede:** conversa só com o IP que você digita, pela porta UDP 47777. Não há outro servidor.
- **Os seus saves:** são copiados para a pasta `saves-copias` antes de conectar.
- **O `MODO-COOP.exe`:** só abre o launcher. O código dele está em [`codigo-exe`](codigo-exe), e você mesmo pode compilar.

**O antivírus pode dar alerta.** Programas que mexem na memória de um jogo se parecem com outros que ele costuma bloquear. Se isso acontecer, confira o código e decida se quer usar. Baixe só desta página ou da página oficial no Nexus Mods.

**Não publique o `.zip` de registros.** Ele tem o IP do seu amigo no Radmin.

Os detalhes estão em [COMO-FUNCIONA.md](COMO-FUNCIONA.md).

## Créditos

Feito por **[JhowRob](https://github.com/jhowrob-cyber)**. A lista completa está em [CREDITOS.md](CREDITOS.md).

## Licença

O código usa a licença [MIT](LICENSE): você pode usar, mudar e distribuir, desde que mantenha o aviso com o nome do autor. As imagens com personagens e o título de South Park não entram nessa licença, porque são dos seus donos.

Projeto de fã, gratuito, sem ligação com a South Park Digital Studios, a Ubisoft ou a Obsidian Entertainment. Você precisa ter o jogo original.
