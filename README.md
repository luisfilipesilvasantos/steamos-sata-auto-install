# SteamOS num PC normal com SSD SATA — pen de instalação automática

Tutorial e scripts para instalar o SteamOS oficial da Valve (imagem de
recuperação do Steam Deck) num PC normal cujo disco é um **SSD SATA**,
sem NVMe.

O instalador da Valve procura sempre `/dev/nvme0n1`. Num SSD SATA ele
para com erro. Estes scripts corrigem isso antes de gravar a pen:

1. Copiam a imagem original (a original nunca é alterada).
2. Corrigem a cópia dentro do WSL Ubuntu:
   - `repair_device.sh` passa a apontar para o disco SATA detetado;
   - `DISK_SUFFIX` fica vazio (partições `sda1`, `sda2`, ...);
   - as chamadas `sanitize_all` (comandos NVMe) são desativadas;
   - é instalado um arranque automático que, ao ligar o PC pela pen,
     deteta o único disco interno, instala o SteamOS nele e desliga o PC.
3. Gravam a cópia corrigida na pen USB em modo raw (DD).
4. Verificam a gravação com SHA256 antes de o Windows voltar a montar a pen.

## Aviso importante

- **A pen USB é apagada por completo.**
- **O SSD interno do PC de destino é apagado por completo** durante a
  instalação. Não há dual-boot nem recuperação dos dados.
- No PC de destino deixa ligado **apenas** o SSD onde o SteamOS vai ficar
  e a pen. Desliga todos os outros discos. O instalador automático aborta
  se não encontrar exatamente um disco interno, mas não abuses da sorte.
- Isto não é suportado pela Valve. Hardware fora da lista oficial
  (por exemplo a Vega 8 de um Ryzen 3 3200G) pode ter problemas de imagem,
  áudio ou Wi-Fi. Se falhar, a alternativa é o
  [Bazzite](https://bazzite.gg/), que imita o SteamOS e suporta PCs normais.

## Requisitos

No PC Windows onde a pen é criada:

- Windows 10/11 com PowerShell.
- WSL com Ubuntu instalado: `wsl --install -d ubuntu`
  (define utilizador e palavra-passe no primeiro arranque).
- A imagem de recuperação do Steam Deck, descarregada da Valve:
  `steamdeck-oobe-repair-...img` (cerca de 7,6 GB extraída).
  Coloca-a na pasta **Downloads**. Se o nome da tua imagem for diferente
  da versão usada aqui (`steamdeck-oobe-repair-20260707.10-3.8.14.img`),
  edita os caminhos no topo de `criar-pen-steamos-auto.ps1`.
- Uma pen USB de 8 GB ou mais. Por omissão o script espera a letra `F:`;
  se a tua pen tiver outra letra, edita `$DriveLetter` no topo do
  `criar-pen-steamos-auto.ps1`.
- Espaço livre no disco do Windows para a cópia corrigida (cerca de 8 GB).

No PC de destino:

- UEFI ligado, Secure Boot desligado, CSM/Legacy desligado.
- Se existir a opção, UMA Frame Buffer 4G (APUs AMD com 16 GB de RAM).
- Teclado, rato e cabo de rede ligados. Monitor/TV na saída da motherboard.

## Como criar a pen

1. Descarrega este repositório (Code → Download ZIP) e extrai tudo para
   uma pasta.
2. Liga a pen USB e confirma a letra dela no Explorador.
3. Corre `criar-pen-steamos-auto.bat`.
4. O script mostra um resumo e pede para escreveres `APAGAR F`
   (com a letra da tua pen). Só depois apaga e grava a pen.
5. A meio, o WSL pede a tua palavra-passe do Ubuntu (sudo) para corrigir
   a imagem.
6. No fim deve aparecer **PEN PRONTA**. Se o Windows pedir para formatar
   a pen, clica **Cancelar**.

Scripts auxiliares, só de leitura:

- `verificar-pen-steamos.bat` — compara o SHA256 da pen com o da imagem
  corrigida. Nota: depois de o Windows montar a pen, ele pode escrever
  nela (por exemplo System Volume Information) e o hash deixa de bater
  certo, mesmo com a pen boa.
- `diagnostico-pen-steamos.bat` — compara pen e imagem em blocos de 4 MiB
  e mostra onde diferem. Se forem só 2 ou 3 blocos, é o Windows a montar
  a pen, não é corrupção da gravação.

## Como instalar no PC de destino

1. PC desligado. Só o SSD de destino ligado, mais a pen numa porta USB
   traseira. TV/monitor já ligado e na entrada certa.
2. Liga o PC e abre o menu de arranque (normalmente F8, F11 ou F12).
3. Escolhe a entrada UEFI da pen. Se aparecerem duas partições UEFI
   (1 e 2), escolhe a **1**; a 2 é a cópia de reserva.
4. O desktop de recuperação arranca e a janela do instalador automático
   (`auto_install_sata`) abre sozinha.
5. Se aparecer **Proceed / Cancel**, clica **Proceed** — é a confirmação
   para apagar o SSD.
6. Não cliques no ícone "Wipe Device & Install SteamOS": o automático já
   está a fazer esse trabalho, corrigido para SATA.
7. A mensagem `Skipping update due unsupported hardware revision` é
   normal: é a atualização de firmware do Steam Deck a ser saltada num
   PC que não é um Deck.
8. A fase `dd` escreve vários GB no SSD e é a mais demorada. Conta com
   10 a 30 minutos no total. Mexe o rato de vez em quando para o ecrã
   não escurecer por inatividade.
9. No fim o PC desliga-se sozinho. Tira a pen com ele desligado e volta
   a ligar: deve arrancar o SteamOS instalado, para configurares idioma,
   rede e conta Steam.

## Problemas conhecidos

- **Imagem verde/rosa ou metade do ecrã:** em TVs por HDMI o formato de
  cor pode vir trocado no desktop de recuperação. O ponteiro do rato
  mexe e o instalador continua a trabalhar por trás. Trocar de entrada
  HDMI e voltar, ou desligar e voltar a ligar o cabo, às vezes limpa.
- **Áudio com um traço no desktop de recuperação:** esse ambiente é
  mínimo e pode não carregar o áudio HDMI. O que conta é o sistema
  instalado depois do primeiro arranque.
- **A pen não arranca:** confirma UEFI ligado, Secure Boot e CSM
  desligados, e tenta a partição UEFI 2 ou outra porta USB traseira.
- **O instalador aborta por não encontrar um único disco:** desliga
  todos os discos exceto o SSD de destino e a pen, incluindo discos
  USB externos.

## Como funciona a correção

Dentro da imagem, na partição `home`, está
`deck/tools/repair_device.sh`. A correção faz três coisas:

```sh
DISK=/dev/sda        # em vez de /dev/nvme0n1 (detetado no arranque)
DISK_SUFFIX=         # partições sda1..sda8, não nvme0n1p1..p8
# sanitize_all       # comandos NVMe desativados num SSD SATA
```

Um symlink `/dev/nvme0n1 -> /dev/sda` não chega: o instalador corre
comandos reais de sanitize NVMe que um SSD SATA não sabe responder, e
espera partições `nvme0n1p1` a `p8` que o kernel nunca cria para SATA.

O patch é aplicado sem montar a partição ext4 (o kernel do WSL por
vezes recusa montá-la): o script lê a tabela de partições da imagem e
usa `debugfs` para ler e escrever os ficheiros lá dentro.

## Hardware testado

- Ryzen 3 3200G, 16 GB RAM, SSD SATA, TV por HDMI.
- Imagem `steamdeck-oobe-repair-20260707.10-3.8.14.img` (SteamOS 3.8.14).
- Resultado real (dezembro de 2026): a instalação terminou com
  "Reimage complete", o PC arrancou do SSD SATA e entrou na configuração
  inicial e nas atualizações do SteamOS.

## Licença

Scripts livres para usar e adaptar. O SteamOS e a imagem de recuperação
são da Valve; descarrega-os dos canais oficiais.
