# v1.6.28: o launcher roda este arquivo escondido, com -Painel (pasta onde
# ele le o ESTADO.json e cria o arquivo SAIR). Sem -Painel, tela preta normal.
param([string]$Painel = "", [string]$Ip = "", [string]$Papel = "", [int]$Pai = 0)
# GhostSync.ps1 - SINCRONIA FANTASMA 2 PCs (v1.6.5)
# Le a posicao do MEU Kid e manda por UDP pro outro PC (Radmin),
# junto com o CODIGO da minha area e a minha VELOCIDADE;
# recebe a posicao, o codigo e a velocidade do Kid dele e
# escreve no MEU companion (Butters) em loop maximo,
# repetindo o caminho dele com ~70 ms de atraso
# (interpolacao entre pacotes) - mas SO se os dois
# estivermos na MESMA area (codigos iguais). Os dois PCs
# rodam o MESMO kit, cada um digita o IP Radmin do OUTRO.
# NOVIDADE v1.6.5: escrita do PASSO do fantasma - o
# escritor tambem escreve o CODIGO DE LOCOMOCAO no
# no de animacao (id=12) do companion (+0x20
# desejado e +0x18 atual): 79 andando, 80 correndo,
# seguindo a velocidade real do deslocamento. Sem
# isso o fantasma era arrastado na pose de perfil
# (parado), deslizando. RESTRICAO: o escritor SO
# escreve 79 ou 80 nesses campos, e SO enquanto o
# fantasma se move; parado, nao escreve o codigo e
# o controle volta pra IA do jogo.
# NOVIDADE v1.6.4: correcao do OLHAR do fantasma - o
# escritor tambem escreve a DIRECAO DO DESLOCAMENTO no
# no de animacao (id=12) do companion, pra ele andar
# virado pra onde anda (fim do andar de costas).
# A direcao e calculada LOCALMENTE, da velocidade do
# caminho recebido: o pacote NAO mudou (20 bytes, o
# mesmo da v1.6.3). A v1.6.5 CONVERSA com a v1.6.3 e
# com a v1.6.4, mas o passo corrigido so aparece em
# quem roda a v1.6.5 - recomendado os DOIS PCs na
# v1.6.5. Com a v1.6.2 ou anterior NAO conversa
# (pacote diferente).
# Uso: GHOST-SYNC.bat, jogo ABERTO NO MUNDO nos DOIS PCs.

$ErrorActionPreference = "Stop"

$cs = @"
using System;
using System.Collections.Generic;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public class SPGhost
{
    [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr OpenProcess(int access, bool inherit, int pid);
    [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
    static extern bool ReadProcessMemory(IntPtr h, IntPtr addr, byte[] buf, int size, out IntPtr read);
    [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
    static extern bool WriteProcessMemory(IntPtr h, IntPtr addr, byte[] buf, int size, out IntPtr written);
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);

    IntPtr handle = IntPtr.Zero;
    int pid;
    long recKid, recBut, elemBut;
    long node12But = 0;
    public string ResolveInfo = "";

    UdpClient udpSend, udpRecv;
    Thread tSend, tRecv, tWrite, tGuard, tArea;
    volatile bool running = false;
    long lastPktMs = 0;
    // Buffer de interpolacao (jitter buffer, v1.6.3):
    // os ultimos 16 alvos recebidos (instante de
    // chegada, posicao e velocidade do Kid do
    // parceiro). O escritor repete o caminho dele com
    // ~70 ms de atraso, interpolando entre os pacotes
    // em vez de perseguir cada pacote que chega.
    const int BUF_N = 16;
    long[] bufT = new long[BUF_N];
    float[] bufX = new float[BUF_N];
    float[] bufY = new float[BUF_N];
    float[] bufVX = new float[BUF_N];
    float[] bufVY = new float[BUF_N];
    int bufHead = 0;
    int bufCount = 0;
    object bufLock = new object();
    public volatile float RecvRatePerSec = 0;
    long lastRecvMs = 0;
    float recvIntervalEma = 0;
    // Remetente: velocidade do proprio Kid, suavizada.
    float sendPrevX, sendPrevY;
    long sendPrevMs = 0;
    bool sendHavePrev = false;
    float sendVelX = 0, sendVelY = 0;
    float curX, curY;
    float velX, velY;
    bool haveCur = false;
    // Olhar do fantasma (v1.6.4): velocidade do ponto-
    // alvo medida em janelas de ~30 ms e bucket de
    // direcao (0=left 1=right 2=front 3=back) com
    // histerese (margem de 1.3x no eixo OU
    // persistencia de ~80 ms).
    float aimVelX = 0, aimVelY = 0;
    float aimPrevX, aimPrevY;
    long aimPrevMs = 0;
    bool aimHavePrev = false;
    int lookBucket = -1;
    int lookCand = -1;
    long lookCandMs = 0;
    // Passo do fantasma (v1.6.5): codigo de locomocao
    // (79=andando, 80=correndo) com histerese na
    // fronteira (entra em corrida acima de 6.8 un/s,
    // sai abaixo de 6.2 un/s). StepState pro status:
    // 0=off, 1=walk, 2=run.
    bool stepRunning = false;
    public volatile int StepState = 0;
    public long SentCount = 0, RecvCount = 0;
    public bool Writing = false;
    public volatile bool ChainValid = false;
    public volatile bool LookOn = false;
    public volatile int LookDir = -1;
    public volatile bool StalePaused = false;
    public volatile int MyAreaCode = 0;
    public volatile int PartnerAreaCode = 0;
    public volatile bool AreaDifferent = false;
    System.Diagnostics.Stopwatch clock = new System.Diagnostics.Stopwatch();

    // ===== ATAQUE DO FANTASMA (v1.6.6) =====
    // No de animacao: +0x18 = estado NOVO, +0x20 =
    // ANTERIOR, 85 = w_attack. O jogo chama o worker
    // quando os dois diferem. O hook segura o golpe
    // por 1 s, senao a IA corta em ~33 ms.
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern IntPtr VirtualAllocEx(IntPtr h, IntPtr addr, int size, int type, int protect);
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern bool FlushInstructionCache(IntPtr h, IntPtr addr, IntPtr size);

    const long WORKER = 0x8C8B00;
    static readonly byte[] ORIG = { 0x55, 0x8B, 0xEC, 0x81, 0xEC, 0x94, 0x00, 0x00, 0x00 };
    long hdr = 0, stubAddr = 0, node12Kid = 0, atkNode = 0;
    public volatile bool HookOn = false;
    int atkSeq = 0, lastRemoteSeq = -1;
    uint kidPrev = 0;
    volatile int pendingDir = -1;
    int atkState = 0;   // 0 livre, 1 armado, 2 segurando, 3 soltando
    long atkSince = 0;
    public int AtkSent = 0, AtkRecv = 0, AtkDone = 0, AtkFail = 0;

    bool WriteRaw(long addr, byte[] b)
    {
        IntPtr w;
        return WriteProcessMemory(handle, new IntPtr(addr), b, b.Length, out w) && w.ToInt32() == b.Length;
    }

    byte[] ReadRaw(long addr, int n)
    {
        byte[] b = new byte[n];
        IntPtr r;
        if (!ReadProcessMemory(handle, new IntPtr(addr), b, n, out r) || r.ToInt32() != n) return null;
        return b;
    }

    static bool Same(byte[] a, byte[] b)
    {
        if (a == null || b == null || a.Length != b.Length) return false;
        for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false;
        return true;
    }

    public static byte[] BuildStub(uint hdrAddr, uint stubAt)
    {
        // cabecalho: +0 comando (1 ataca, 2 segura),
        // +4 direcao, +8 no do Butters, +12 disparos.
        List<byte> s = new List<byte>();
        s.Add(0x9C); s.Add(0x60);                        // pushfd, pushad
        s.Add(0xB8); s.AddRange(BitConverter.GetBytes(hdrAddr)); // mov eax,hdr
        // v1.6.15: +0x18 pedido (1 pede, 2 rodando, 3 feito), +0x1C corpo
        // (comp 0x39), +0x20 resposta, +0x24 no, +0x28 estado do golpe,
        // +0x2C rotina a chamar, +0x30 encaixe, +0x40 nome.
        // A rotina roda na thread do jogo.
        s.AddRange(new byte[] { 0x83, 0x78, 0x18, 0x01 });
        int jp1 = s.Count; s.Add(0x75); s.Add(0);
        s.AddRange(new byte[] { 0x3B, 0x48, 0x24 });
        int jp2 = s.Count; s.Add(0x75); s.Add(0);
        s.AddRange(new byte[] { 0xC7, 0x40, 0x18, 2, 0, 0, 0, 0x50, 0x51, 0x8B, 0x48, 0x1C, 0xFF, 0x50, 0x2C });
        s.AddRange(new byte[] { 0x8B, 0xD0, 0x59, 0x58, 0x89, 0x50, 0x20, 0xC7, 0x40, 0x18, 3, 0, 0, 0 });
        s[jp1 + 1] = (byte)(s.Count - (jp1 + 2)); s[jp2 + 1] = (byte)(s.Count - (jp2 + 2));
        s.AddRange(new byte[] { 0x3B, 0x48, 0x08 });     // cmp ecx,[eax+8]
        int jOut1 = s.Count; s.Add(0x75); s.Add(0);
        s.AddRange(new byte[] { 0x83, 0x38, 0x00 });     // cmp [eax],0
        int jCmd = s.Count; s.Add(0x75); s.Add(0);
        s.AddRange(new byte[] { 0x83, 0x78, 0x10, 0x00 }); // cmp [eax+16],0
        int jOut4 = s.Count; s.Add(0x74); s.Add(0);
        s.AddRange(new byte[] { 0x8B, 0x50, 0x10, 0x89, 0x51, 0x18 });
        s.AddRange(new byte[] { 0x8B, 0x50, 0x14, 0x89, 0x91, 0x18, 0x03, 0, 0 });
        int jOut5 = s.Count; s.Add(0xEB); s.Add(0);
        s[jCmd + 1] = (byte)(s.Count - (jCmd + 2));
        s.AddRange(new byte[] { 0x83, 0x38, 0x02 });     // cmp [eax],2
        int jArm = s.Count; s.Add(0x75); s.Add(0);
        s.AddRange(new byte[] { 0x8B, 0x51, 0x20, 0x89, 0x51, 0x18 });
        s.AddRange(new byte[] { 0x8B, 0x91, 0x14, 0x03, 0, 0, 0x89, 0x91, 0x18, 0x03, 0, 0 });
        int jOut2 = s.Count; s.Add(0xEB); s.Add(0);
        s[jArm + 1] = (byte)(s.Count - (jArm + 2));
        s.AddRange(new byte[] { 0x83, 0x38, 0x01 });     // cmp [eax],1
        int jOut3 = s.Count; s.Add(0x75); s.Add(0);
        s.AddRange(new byte[] { 0x8B, 0x50, 0x28, 0x89, 0x51, 0x18 });
        s.AddRange(new byte[] { 0x8B, 0x50, 0x04, 0x89, 0x91, 0x18, 0x03, 0, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0 });
        s.AddRange(new byte[] { 0xFF, 0x40, 0x0C });     // inc [eax+12]
        int fim = s.Count;
        s[jOut1 + 1] = (byte)(fim - (jOut1 + 2));
        s[jOut2 + 1] = (byte)(fim - (jOut2 + 2));
        s[jOut3 + 1] = (byte)(fim - (jOut3 + 2));
        s[jOut4 + 1] = (byte)(fim - (jOut4 + 2));
        s[jOut5 + 1] = (byte)(fim - (jOut5 + 2));
        s.Add(0x61); s.Add(0x9D);                        // popad, popfd
        s.AddRange(ORIG);
        s.Add(0xE9);
        s.AddRange(BitConverter.GetBytes((int)((WORKER + 9) - (stubAt + s.Count + 4))));
        return s.ToArray();
    }

    // v1.6.16: rotinas que o desvio chama (0 liga pacote, 1 poe peca, 2 tira).
    public static byte[] Rotina(uint hd, uint func, int tipo)
    {
        List<byte> s = new List<byte>();
        for (int i = 0; i <= tipo && tipo < 2; i++) { s.Add(0x6A); s.Add(0); }
        if (tipo < 2) { s.Add(0x68); s.AddRange(BitConverter.GetBytes(hd + 0x40)); }
        if (tipo > 0) { s.Add(0x68); s.AddRange(BitConverter.GetBytes(hd + 0x30)); }
        s.Add(0xB8); s.AddRange(BitConverter.GetBytes(func)); s.Add(0xFF); s.Add(0xD0); s.Add(0xC3); return s.ToArray();
    }
    const long POE = 0x843140, TIRA = 0x843280;
    static readonly byte[] POE_OK = { 0x55, 0x8B, 0xEC, 0x51, 0x56, 0x8B, 0x75, 0x0C }, TIRA_OK = { 0x55, 0x8B, 0xEC, 0xA1 };

    public bool InstallHook()
    {
        byte[] atual = ReadRaw(WORKER, 9);
        if (atual == null) return false;
        // Sobra de uma janela fechada no X: devolve o original.
        if (atual[0] == 0xE9 && WriteRaw(WORKER, ORIG)) atual = ReadRaw(WORKER, 9);
        if (!Same(atual, ORIG)) return false;
        IntPtr h = VirtualAllocEx(handle, IntPtr.Zero, 0x1000, 0x3000, 0x40);
        IntPtr c = VirtualAllocEx(handle, IntPtr.Zero, 0x1000, 0x3000, 0x40);
        if (h == IntPtr.Zero || c == IntPtr.Zero) return false;
        hdr = h.ToInt64(); stubAddr = c.ToInt64();
        if (!WriteRaw(hdr, new byte[0x80]) || !WriteRaw(stubAddr, BuildStub((uint)hdr, (uint)stubAddr))) return false;
        if (!WriteRaw(stubAddr + 0x200, Rotina((uint)hdr, (uint)BIND, 0)) || !WriteRaw(stubAddr + 0x240, Rotina((uint)hdr, (uint)POE, 1)) || !WriteRaw(stubAddr + 0x280, Rotina((uint)hdr, (uint)TIRA, 2))) return false;
        byte[] p = { 0xE9, 0, 0, 0, 0, 0x90, 0x90, 0x90, 0x90 };
        Array.Copy(BitConverter.GetBytes((int)(stubAddr - (WORKER + 5))), 0, p, 1, 4);
        bool ok = WriteRaw(WORKER, p) && Same(ReadRaw(WORKER, 9), p);
        FlushInstructionCache(handle, new IntPtr(WORKER), new IntPtr(9));
        if (!ok) WriteRaw(WORKER, ORIG);
        HookOn = ok;
        return ok;
    }

    // ===== OBJETOS QUEBRADOS (v1.6.12) =====
    // Cada PC manda a lista dos s_<area>_dst_* quebrados da sala.
    // Quem tem o mesmo objeto inteiro chama a funcao de dano do
    // proprio jogo (0x8B5E60), na thread dele, pelo desvio no
    // update 0x6294F0 (testado no kit quebra-objeto).
    const long ALVO_Q = 0x6294F0; const uint VT_VIDA = 0xBEF384;
    static readonly byte[] ORIG_Q = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x68 };
    static readonly byte[] DANO_Q = { 0x55, 0x8B, 0xEC, 0x0F, 0x57, 0xC0, 0x83, 0xEC, 0x10, 0x53, 0x8B, 0xD9 };
    long hdrQ = 0; Thread tQuebra;
    public volatile bool QuebraOn = false;
    public volatile int QuebraFeitos = 0, QuebraFalhas = 0, QuebraVistos = 0;
    public List<string> Quebras = new List<string>();
    class Obj { public string Nome; public long Vida, Desde; public bool Quebrado; }
    List<Obj> objs = new List<Obj>();
    HashSet<string> pedidos = new HashSet<string>();
    int pedidosArea = 0; long pedidosMs = -10000;
    object pedidosLock = new object();

    // Cabecalho: +0 comando (1 pede, 2 rodando, 3 feito, 4 recusado),
    // +4 thread, +8 trocas de thread, +12 chamadas, +16 vida,
    // +20/+24 atacante, +0x1C objeto de movimento do Butters (0 =
    // nao pausar), +0x20 vezes sem a pausa, +0x40 dados do golpe (0x64 bytes).
    public static byte[] StubQuebra(uint h, uint em, uint alvo, uint vt, uint vtPorta) { return StubQuebra(h, em, alvo, vt, vtPorta, VT_MISSAO); }
    public static byte[] StubQuebra(uint h, uint em, uint alvo, uint vt, uint vtPorta, uint vtMissao) { return StubQuebra(h, em, alvo, vt, vtPorta, vtMissao, VT_PALCO, ACHA_B, COMECA_B, ACHA_R); }
    public static byte[] StubQuebra(uint h, uint em, uint alvo, uint vt, uint vtPorta, uint vtMissao, uint vtPalco, uint acha, uint comeca, uint achaReg)
    {
        List<byte> s = new List<byte>();
        s.AddRange(new byte[] { 0x9C, 0x60, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        // v1.6.13: se este update e o do Butters, liga a pausa aqui
        // dentro. De fora, as vezes o jogo passava antes do kit.
        s.AddRange(new byte[] { 0x3B, 0x48, 0x1C, 0x75, 0x13, 0xF6, 0x81, 0x50, 0x03, 0, 0, 0x02, 0x75, 0x0A });
        s.AddRange(new byte[] { 0xFF, 0x40, 0x20, 0x80, 0x89, 0x50, 0x03, 0, 0, 0x02 });
        // v1.6.30: a posicao no objeto de andar (que o jogo cria e apaga a
        // toda hora) e gravada AQUI, na thread do jogo. De fora, o jogo
        // podia apagar o objeto entre a conferencia e a escrita: crash.
        // +0x2C quantas vezes ainda vale, +0x30 x, +0x34 y, +0x38 total.
        List<byte> w = new List<byte>();
        w.AddRange(new byte[] { 0xFF, 0x40, 0x38, 0x8B, 0x70, 0x30, 0x8B, 0x78, 0x34, 0x81, 0x3A }); w.AddRange(BitConverter.GetBytes(VT_ANDA));
        w.AddRange(new byte[] { 0x75, 0x08, 0x89, 0x72, 0x08, 0x89, 0x7A, 0x10, 0xEB, 0x14, 0x81, 0x3A }); w.AddRange(BitConverter.GetBytes(VT_DONO));
        w.AddRange(new byte[] { 0x75, 0x0C, 0x89, 0x72, 0x24, 0x89, 0x7A, 0x2C, 0x89, 0x72, 0x30, 0x89, 0x7A, 0x38 });
        s.AddRange(new byte[] { 0x3B, 0x48, 0x1C, 0x75, (byte)(19 + w.Count), 0x83, 0x78, 0x2C, 0, 0x74, (byte)(13 + w.Count), 0xFF, 0x48, 0x2C });
        s.AddRange(new byte[] { 0x8B, 0x91, 0xE8, 0x02, 0, 0, 0x85, 0xD2, 0x74, (byte)w.Count }); s.AddRange(w);
        s.AddRange(new byte[] { 0x64, 0x8B, 0x15, 0x24, 0, 0, 0 });
        s.AddRange(new byte[] { 0x39, 0x50, 0x04, 0x74, 0x06 });
        s.AddRange(new byte[] { 0x89, 0x50, 0x04, 0xFF, 0x40, 0x08 });
        s.AddRange(new byte[] { 0xFF, 0x40, 0x0C });
        // v1.6.17: comando 5 = porta (+16 porta, +20/+24 quem, +0x24 estado).
        s.AddRange(new byte[] { 0x83, 0x38, 0x05 });
        int g1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(vtPorta));
        int g2 = s.Count; s.AddRange(new byte[] { 0x74, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        int g3 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[g2 + 1] = (byte)(s.Count - (g2 + 2));
        s.AddRange(new byte[] { 0x6A, 0, 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0xFF, 0x70, 0x24, 0x8B, 0x11, 0xFF, 0x52, 0x4C });
        s.Add(0xB8); s.AddRange(BitConverter.GetBytes(h)); s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        s[g1 + 1] = (byte)(s.Count - (g1 + 2)); s[g3 + 1] = (byte)(s.Count - (g3 + 2));
        // v1.6.25: comando 6 = missao (+16 componente, +20 codigo,
        // +24 estado, +0x28 tipo: 0 missao, 1 objetivo, 2 amigo).
        s.AddRange(new byte[] { 0x83, 0x38, 0x06 });
        int m1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(vtMissao));
        int m2 = s.Count; s.AddRange(new byte[] { 0x74, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        int m3 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[m2 + 1] = (byte)(s.Count - (m2 + 2));
        s.AddRange(new byte[] { 0x83, 0x78, 0x28, 0x02 });
        int m6 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0x6A, 1, 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0x8B, 0x11, 0xFF, 0x52, 0x48 }); // amigo: vt+48 (codigo, 1, mostra aviso)
        int m7 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[m6 + 1] = (byte)(s.Count - (m6 + 2));
        s.AddRange(new byte[] { 0x83, 0x78, 0x28, 0x00 });
        int m4 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0x8B, 0x11, 0xFF, 0x52, 0x58 });   // missao: vt+58 (codigo, estado)
        int m5 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[m4 + 1] = (byte)(s.Count - (m4 + 2));
        s.AddRange(new byte[] { 0x6A, 1, 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0x8B, 0x11, 0xFF, 0x52, 0x54 }); // objetivo: vt+54 (codigo, estado, 1)
        s[m5 + 1] = (byte)(s.Count - (m5 + 2)); s[m7 + 1] = (byte)(s.Count - (m7 + 2));
        s.Add(0xB8); s.AddRange(BitConverter.GetBytes(h)); s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        s[m1 + 1] = (byte)(s.Count - (m1 + 2)); s[m3 + 1] = (byte)(s.Count - (m3 + 2));
        // v1.6.35: comando 8 = dispara um gatilho (+16 componente, +20/+24
        // quem entrou). v1.6.39: chama a entrada completa do jogo (0x764230),
        // a mesma de quando alguem pisa nele: avisa os 3 eventos e gasta o
        // uso unico (+0x30). So o vt+54 nao abria a conversa.
        s.AddRange(new byte[] { 0x83, 0x38, 0x08 });
        int k1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(VT_GATILHO));
        int k2 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0xBA }); s.AddRange(BitConverter.GetBytes(ENTRA_GAT)); s.AddRange(new byte[] { 0xFF, 0xD2, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        int k3 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[k2 + 1] = (byte)(s.Count - (k2 + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        s[k1 + 1] = (byte)(s.Count - (k1 + 2)); s[k3 + 1] = (byte)(s.Count - (k3 + 2));
        // v1.6.41: comando 10 = toca uma cena (+16 componente 0x3E), como o
        // start_scene do jogo.
        s.AddRange(new byte[] { 0x83, 0x38, 0x0A });
        int v1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(VT_CENA));
        int v2 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0xBA }); s.AddRange(BitConverter.GetBytes(TOCA_CENA)); s.AddRange(new byte[] { 0xFF, 0xD2, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        int v3 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[v2 + 1] = (byte)(s.Count - (v2 + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        s[v1 + 1] = (byte)(s.Count - (v1 + 2)); s[v3 + 1] = (byte)(s.Count - (v3 + 2));
        // v1.6.42: comando 11 = golpe do parceiro num inimigo da luta (+16
        // vida, +0x40 dano). So na fase 10 e sem ninguem atacando (palco em
        // +0xB8), conferido AQUI, na thread do jogo. +0xB0 vida antes,
        // +0xB4 vida depois.
        s.AddRange(new byte[] { 0x83, 0x38, 0x0B });
        int h1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(vt));
        int h2 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0x8B, 0x90, 0xB8, 0, 0, 0, 0x83, 0x7A, 0x20, 0x0A });
        int h3 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0x83, 0xBA, 0x28, 0x01, 0, 0, 0xFF });
        int h4 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0x8B, 0x51, 0x18, 0x89, 0x90, 0xB0, 0, 0, 0, 0x85, 0xD2 });
        int h5 = s.Count; s.AddRange(new byte[] { 0x7E, 0 });
        s.AddRange(new byte[] { 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0x8D, 0x50, 0x40, 0x52, 0x8B, 0x11, 0xFF, 0x52, 0x5C, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0x8B, 0x48, 0x10, 0x8B, 0x51, 0x18, 0x89, 0x90, 0xB4, 0, 0, 0, 0xC7, 0x00, 3, 0, 0, 0 });
        int h6 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[h2 + 1] = (byte)(s.Count - (h2 + 2)); s[h3 + 1] = (byte)(s.Count - (h3 + 2)); s[h4 + 1] = (byte)(s.Count - (h4 + 2)); s[h5 + 1] = (byte)(s.Count - (h5 + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        s[h1 + 1] = (byte)(s.Count - (h1 + 2)); s[h6 + 1] = (byte)(s.Count - (h6 + 2));
        // v1.6.43: comando 12 = o jogo confere se a luta acabou (+16 palco),
        // como no comeco de cada turno. So da o fim se todos cairam. So na
        // fase 10 e sem ninguem atacando. +0xB4 = 1 se acabou.
        s.AddRange(new byte[] { 0x83, 0x38, 0x0C });
        int f1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(vtPalco));
        int f2 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0x83, 0x79, 0x20, 0x0A });
        int f3 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0x83, 0xB9, 0x28, 0x01, 0, 0, 0xFF });
        int f4 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0xBA }); s.AddRange(BitConverter.GetBytes(CONFERE_B)); s.AddRange(new byte[] { 0xFF, 0xD2, 0x8B, 0xD0, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0x89, 0x90, 0xB4, 0, 0, 0, 0xC7, 0x00, 3, 0, 0, 0 });
        int f5 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[f2 + 1] = (byte)(s.Count - (f2 + 2)); s[f3 + 1] = (byte)(s.Count - (f3 + 2)); s[f4 + 1] = (byte)(s.Count - (f4 + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        s[f1 + 1] = (byte)(s.Count - (f1 + 2)); s[f5 + 1] = (byte)(s.Count - (f5 + 2));
        // v1.6.44: comando 13 = ordem do menu para o Butters (+16 componente
        // 0x26, +0x100 ordem de 0x8C bytes, +0xB8 palco). Se +0x14 nao e 0
        // (componente 0x28), troca a mira para +0x24/+0x28 no MESMO quadro.
        // So na fase 10, na vez do Butters e sem ninguem atacando.
        s.AddRange(new byte[] { 0x83, 0x38, 0x0D });
        int t1 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x90, 0xB8, 0, 0, 0, 0x81, 0x3A }); s.AddRange(BitConverter.GetBytes(vtPalco));
        int t2 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x83, 0x7A, 0x20, 0x0A });
        int t3 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x83, 0xBA, 0x28, 0x01, 0, 0, 0xFF });
        int t4 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x8A, 0x80, 0x02, 0, 0, 0x3B, 0x8A, 0xF8, 0, 0, 0 });
        int t5 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x48, 0x10, 0x83, 0x79, 0x04, 0x26 });
        int t6 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x48, 0x14, 0x85, 0xC9 });
        int t7 = s.Count; s.AddRange(new byte[] { 0x74, 0, 0x83, 0x79, 0x04, 0x28 });
        int t8 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0xFF, 0x70, 0x28, 0xFF, 0x70, 0x24, 0xBA }); s.AddRange(BitConverter.GetBytes(POE_ALVO)); s.AddRange(new byte[] { 0xFF, 0xD2, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s[t7 + 1] = (byte)(s.Count - (t7 + 2));
        s.AddRange(new byte[] { 0x8B, 0x48, 0x10, 0x8D, 0x90, 0, 0x01, 0, 0, 0x52, 0xBA }); s.AddRange(BitConverter.GetBytes(PORTA_ORD)); s.AddRange(new byte[] { 0xFF, 0xD2, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        int t9 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        foreach (int tj in new int[] { t2, t3, t4, t5, t6, t8 }) s[tj + 1] = (byte)(s.Count - (tj + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        s[t1 + 1] = (byte)(s.Count - (t1 + 2)); s[t9 + 1] = (byte)(s.Count - (t9 + 2));
        // v1.6.46: comando 14 = vida do Kid ou do Butters (+16 vida, +0xB8
        // palco). De pe: +0x40 vida, com +0x14 = 0 soma, 1 poe esse valor
        // (vt+0x78 do jogo). Caido: levanta com a parte +0x44 da vida cheia
        // (LEVANTA, a mesma funcao do item de reviver). So na fase 10 e sem
        // ninguem atacando. +0xB0 vida antes, +0xB4 depois.
        s.AddRange(new byte[] { 0x83, 0x38, 0x0E });
        int v1a = s.Count; s.AddRange(new byte[] { 0x0F, 0x85, 0, 0, 0, 0, 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(vt));
        int v2a = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x90, 0xB8, 0, 0, 0, 0x83, 0x7A, 0x20, 0x0A });
        int v3a = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x83, 0xBA, 0x28, 0x01, 0, 0, 0xFF });
        int v4a = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x51, 0x18, 0x89, 0x90, 0xB0, 0, 0, 0, 0x85, 0xD2 });
        int v5a = s.Count; s.AddRange(new byte[] { 0x7E, 0, 0xF3, 0x0F, 0x10, 0x40, 0x40, 0x83, 0x78, 0x14, 0, 0x75, 0x05, 0xF3, 0x0F, 0x58, 0x41, 0x18, 0x6A, 0, 0x51, 0xF3, 0x0F, 0x11, 0x04, 0x24, 0x8B, 0x11, 0xFF, 0x52, 0x78 });
        int v6a = s.Count; s.AddRange(new byte[] { 0xEB, 0 }); s[v5a + 1] = (byte)(s.Count - (v5a + 2));
        s.AddRange(new byte[] { 0xF3, 0x0F, 0x10, 0x40, 0x44, 0x51, 0xF3, 0x0F, 0x11, 0x04, 0x24, 0xBA }); s.AddRange(BitConverter.GetBytes(LEVANTA)); s.AddRange(new byte[] { 0xFF, 0xD2 });
        s[v6a + 1] = (byte)(s.Count - (v6a + 2)); s.Add(0xB8); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0x8B, 0x48, 0x10, 0x8B, 0x51, 0x18, 0x89, 0x90, 0xB4, 0, 0, 0, 0xC7, 0x00, 3, 0, 0, 0 });
        int v7a = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        foreach (int vj in new int[] { v2a, v3a, v4a }) s[vj + 1] = (byte)(s.Count - (vj + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        Longe(s, v1a); s[v7a + 1] = (byte)(s.Count - (v7a + 2));
        // v1.6.52: comando 15 = carrega a animacao de um movel (+16 componente
        // 0x3E, +20 dono dele). Comando 16 = leva o NPC pro movel no mesmo
        // quadro: vai (+0x2E0), fica (+0x300), usa (+0x2E0). Respostas em
        // +0x324. As funcoes do jogo conferem se os dois ainda existem.
        JuntaB(s, 0x83, 0x38, 0x0F, 0x75, 0); int n1 = s.Count - 1;
        JuntaB(s, 0xC7, 0x00, 4, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39); s.AddRange(BitConverter.GetBytes(VT_CENA)); JuntaB(s, 0x75, 0); int n2 = s.Count - 1;
        JuntaB(s, 0x8B, 0x50, 0x14, 0x39, 0x51, 0x0C, 0x75, 0); int n3 = s.Count - 1;
        JuntaB(s, 0xC7, 0x00, 2, 0, 0, 0, 0xC7, 0x81, 0xF8, 4, 0, 0, 1, 0, 0, 0, 0xBA); s.AddRange(BitConverter.GetBytes(MOVEL_CARGA));
        JuntaB(s, 0xFF, 0xD2, 0xB8); s.AddRange(BitConverter.GetBytes(h)); JuntaB(s, 0xC7, 0x00, 3, 0, 0, 0);
        foreach (int nj in new int[] { n1, n2, n3 }) s[nj] = (byte)(s.Count - (nj + 1));
        JuntaB(s, 0x83, 0x38, 0x10, 0x75, 0); n1 = s.Count - 1; JuntaB(s, 0xC7, 0x00, 2, 0, 0, 0);
        int[] nDado = { 0xE0, 0, 0xE0 }, nAlto = { 2, 3, 2 }; uint[] nFunc = { NPC_VAI, NPC_FICA, NPC_USA }; n2 = 0;
        for (int nk = 0; nk < 3; nk++)
        {
            JuntaB(s, 0x8D, 0x90, nDado[nk], nAlto[nk], 0, 0, 0x52, 0x6A, 0, 0xBA); s.AddRange(BitConverter.GetBytes(nFunc[nk]));
            JuntaB(s, 0xFF, 0xD2, 0x83, 0xC4, 8, 0x8B, 0xC8, 0xB8); s.AddRange(BitConverter.GetBytes(h)); JuntaB(s, 0x89, 0x88, 0x24 + 4 * nk, 3, 0, 0);
            if (nk == 0) { JuntaB(s, 0x85, 0xC9, 0x75, 8, 0xC7, 0x00, 4, 0, 0, 0, 0xEB, 0); n2 = s.Count - 1; }
        }
        JuntaB(s, 0xC7, 0x00, 3, 0, 0, 0);
        foreach (int nj in new int[] { n1, n2 }) s[nj] = (byte)(s.Count - (nj + 1));
        // v1.6.55: comando 17 = manda quem passeia pra um ponto do caminho.
        // +0x34C componente 0x26, +0x350 ida (0) ou volta (1), dados em
        // +0x330, resposta em +0x348.
        JuntaB(s, 0x83, 0x38, 0x11, 0x75, 0); n1 = s.Count - 1; JuntaB(s, 0xC7, 0x00, 4, 0, 0, 0);
        JuntaB(s, 0x8B, 0x88, 0x4C, 3, 0, 0, 0x81, 0x39); s.AddRange(BitConverter.GetBytes(VT_CABECA)); JuntaB(s, 0x75, 0); n2 = s.Count - 1;
        JuntaB(s, 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x90, 0x50, 3, 0, 0, 0x89, 0x91, 0x54, 3, 0, 0);
        // +0x354 = 1: antes leva ele ate o ponto (teleport_object_to_object).
        JuntaB(s, 0x83, 0xB8, 0x54, 3, 0, 0, 0, 0x74, 0); n3 = s.Count - 1; JuntaB(s, 0x8D, 0x90, 0x30, 3, 0, 0, 0x52, 0x6A, 0, 0xBA); s.AddRange(BitConverter.GetBytes(NPC_VAI));
        JuntaB(s, 0xFF, 0xD2, 0x83, 0xC4, 8, 0xB8); s.AddRange(BitConverter.GetBytes(h)); s[n3] = (byte)(s.Count - (n3 + 1));
        JuntaB(s, 0x8D, 0x90, 0x30, 3, 0, 0, 0x52, 0x6A, 0, 0xBA); s.AddRange(BitConverter.GetBytes(NPC_PONTO));
        JuntaB(s, 0xFF, 0xD2, 0x83, 0xC4, 8, 0x8B, 0xC8, 0xB8); s.AddRange(BitConverter.GetBytes(h)); JuntaB(s, 0x89, 0x88, 0x48, 3, 0, 0, 0xC7, 0x00, 3, 0, 0, 0);
        foreach (int nj in new int[] { n1, n2 }) s[nj] = (byte)(s.Count - (nj + 1));
        // v1.6.36: comando 9 = desliga um gatilho (+16), como o
        // trigger_set_enabled do jogo: vt+48(0).
        s.AddRange(new byte[] { 0x83, 0x38, 0x09 });
        int q1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(VT_GATILHO));
        int q2 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0x6A, 0, 0x8B, 0x11, 0xFF, 0x52, 0x48, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        int q3 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[q2 + 1] = (byte)(s.Count - (q2 + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        s[q1 + 1] = (byte)(s.Count - (q1 + 2)); s[q3 + 1] = (byte)(s.Count - (q3 + 2));
        // v1.6.33: comando 7 = comecar batalha (+16 palco, +20 codigo,
        // +24 formacao). Como o start_combat do jogo: so se o codigo existe.
        // v1.6.34: +0x24/+0x28 grupo de inimigos da rua. O jogo procura o
        // grupo aqui dentro (sumiu = 0) e tira ele da rua no fim da luta.
        s.AddRange(new byte[] { 0x83, 0x38, 0x07 });
        int b1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(vtPalco));
        int b2 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xFF, 0x70, 0x14, 0xBA }); s.AddRange(BitConverter.GetBytes(acha)); s.AddRange(new byte[] { 0xFF, 0xD2, 0x83, 0xC4, 0x04, 0x85, 0xC0, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        int b3 = s.Count; s.AddRange(new byte[] { 0x74, 0 });
        s.AddRange(new byte[] { 0xFF, 0x70, 0x28, 0xFF, 0x70, 0x24, 0xBA }); s.AddRange(BitConverter.GetBytes(achaReg)); s.AddRange(new byte[] { 0xFF, 0xD2, 0x83, 0xC4, 0x08, 0x8B, 0xF0, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0x8B, 0x48, 0x10, 0x6A, 1, 0x6A, 1, 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0x56, 0xBA }); s.AddRange(BitConverter.GetBytes(comeca)); s.AddRange(new byte[] { 0xFF, 0xD2, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        int b4 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[b2 + 1] = (byte)(s.Count - (b2 + 2)); s[b3 + 1] = (byte)(s.Count - (b3 + 2));
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        s[b1 + 1] = (byte)(s.Count - (b1 + 2)); s[b4 + 1] = (byte)(s.Count - (b4 + 2));
        s.AddRange(new byte[] { 0x83, 0x38, 0x01 });
        int j1 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 2, 0, 0, 0, 0x8B, 0x48, 0x10, 0x81, 0x39 }); s.AddRange(BitConverter.GetBytes(vt));
        int j2 = s.Count; s.AddRange(new byte[] { 0x74, 0 });
        s.AddRange(new byte[] { 0xC7, 0x00, 4, 0, 0, 0 });
        int j3 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[j2 + 1] = (byte)(s.Count - (j2 + 2));
        s.AddRange(new byte[] { 0xFF, 0x70, 0x18, 0xFF, 0x70, 0x14, 0x8D, 0x50, 0x40, 0x52, 0x8B, 0x11, 0xFF, 0x52, 0x5C });
        s.Add(0xB8); s.AddRange(BitConverter.GetBytes(h)); s.AddRange(new byte[] { 0xC7, 0x00, 3, 0, 0, 0 });
        s[j1 + 1] = (byte)(s.Count - (j1 + 2)); s[j3 + 1] = (byte)(s.Count - (j3 + 2));
        // v1.6.45: golpe forte do Butters. +0x200 passo (1 armado, 2 janela
        // aberta, 3 apertado, 4 acabou, 5 soltar ja), +0x208 objeto que marca
        // o quadro, +0x20C quadros. O 1o objeto depois da janela volta uma
        // vez por quadro: na 12a volta aperta o botao direito (0x7E), na 14a
        // solta. No teste, um quadro depois disso o golpe ja sai fraco.
        s.AddRange(new byte[] { 0x8B, 0x90, 0, 2, 0, 0, 0x83, 0xFA, 0x05 }); int y1 = s.Count; s.AddRange(new byte[] { 0x0F, 0x84, 0, 0, 0, 0, 0x83, 0xFA, 0x02 });
        int y2 = s.Count; s.AddRange(new byte[] { 0x0F, 0x82, 0, 0, 0, 0, 0x83, 0xFA, 0x03 }); int y3 = s.Count; s.AddRange(new byte[] { 0x0F, 0x87, 0, 0, 0, 0 });
        s.AddRange(new byte[] { 0x8B, 0x4C, 0x24, 0x18, 0x83, 0xB8, 8, 2, 0, 0, 0, 0x75, 0x06, 0x89, 0x88, 8, 2, 0, 0, 0x3B, 0x88, 8, 2, 0, 0 });
        int y4 = s.Count; s.AddRange(new byte[] { 0x0F, 0x85, 0, 0, 0, 0, 0xFF, 0x80, 0x0C, 2, 0, 0, 0x8B, 0x88, 0x0C, 2, 0, 0, 0x83, 0xFA, 0x02 });
        int y5 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x83, 0xF9, 0x0C }); int y6 = s.Count; s.AddRange(new byte[] { 0x0F, 0x85, 0, 0, 0, 0, 0x8B, 0x90, 0xB8, 0, 0, 0, 0x81, 0x3A }); s.AddRange(BitConverter.GetBytes(vtPalco));
        int y7 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x83, 0x7A, 0x20, 0x0A }); int y8 = s.Count; s.AddRange(new byte[] { 0x75, 0, 0x83, 0xBA, 0x28, 0x01, 0, 0, 0xFF });
        int y9 = s.Count; s.AddRange(new byte[] { 0x74, 0, 0xC7, 0x80, 0, 2, 0, 0, 3, 0, 0, 0, 0xC7, 0x80, 0x50, 2, 0, 0, 1, 0, 0, 0, 0x8B, 0x50, 0x0C, 0x89, 0x90, 0x1C, 2, 0, 0 });
        int z1 = s.Count; s.AddRange(new byte[] { 0xEB, 0 }); foreach (int yj in new int[] { y7, y8, y9 }) s[yj + 1] = (byte)(s.Count - (yj + 2));
        s.AddRange(new byte[] { 0xC7, 0x80, 0, 2, 0, 0, 4, 0, 0, 0 }); int z2 = s.Count; s.AddRange(new byte[] { 0xEB, 0 });
        s[y5 + 1] = (byte)(s.Count - (y5 + 2)); s.AddRange(new byte[] { 0x83, 0xF9, 0x0E }); int z3 = s.Count; s.AddRange(new byte[] { 0x75, 0 });
        Longe(s, y1); s.AddRange(new byte[] { 0xC7, 0x80, 0, 2, 0, 0, 4, 0, 0, 0, 0xC7, 0x80, 0x50, 2, 0, 0, 0, 0, 0, 0 });
        s[z1 + 1] = (byte)(s.Count - (z1 + 2)); s.AddRange(new byte[] { 0x6A, 0, 0x8D, 0x88, 0x40, 2, 0, 0, 0x51, 0x8D, 0x88, 0x60, 2, 0, 0, 0x51, 0x6A, 0x7E, 0xBA }); s.AddRange(BitConverter.GetBytes(CLIQUE));
        s.AddRange(new byte[] { 0xFF, 0xD2, 0x83, 0xC4, 0x10, 0x8B, 0xD0, 0xB8 }); s.AddRange(BitConverter.GetBytes(h)); s.AddRange(new byte[] { 0x09, 0x90, 0x10, 2, 0, 0 });
        foreach (int yj in new int[] { y2, y3, y4, y6 }) Longe(s, yj);
        foreach (int yj in new int[] { z2, z3 }) { int salto = s.Count - (yj + 2); if (salto > 127) throw new Exception("salto longo"); s[yj + 1] = (byte)salto; }
        s.AddRange(new byte[] { 0x61, 0x9D }); s.AddRange(ORIG_Q); s.Add(0xE9);
        s.AddRange(BitConverter.GetBytes((int)((long)alvo + 6 - ((long)em + s.Count + 4))));
        return s.ToArray();
    }
    // v1.6.45: desvio na porta das ordens. So olha o Butters (+0x204), e so
    // com o golpe forte armado: ordem 6 com +8=0x8200 = a janela abriu;
    // depois, 0x3F = saiu o golpe forte, 0x40 = saiu o normal (+0x214).
    static void Longe(List<byte> s, int j) { byte[] d = BitConverter.GetBytes(s.Count - (j + 6)); for (int i = 0; i < 4; i++) s[j + 2 + i] = d[i]; }
    public static byte[] StubOrdem(uint h, uint em, uint alvo)
    {
        List<byte> s = new List<byte>(); List<int> fim = new List<int>(), solta = new List<int>(), corta = new List<int>();
        s.AddRange(new byte[] { 0x9C, 0x60, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        // v1.6.51: trava do clique. Com +0x2D0 = este componente (o do Butters),
        // joga fora o que vem do jogador: botao (0x2B com +4 = 0, 8 ou 0xA) e
        // escolha do menu (0x3ED, 0x3F8). O que o kit manda (volta nesta pagina)
        // e as ordens do proprio jogo passam. +0x2D4 conta.
        JuntaB(s, 0x3B, 0x88, 0xD0, 2, 0, 0, 0x75, 0); solta.Add(s.Count - 1);
        JuntaB(s, 0x8B, 0x54, 0x24, 0x24, 0x81, 0xEA); s.AddRange(BitConverter.GetBytes(em & 0xFFFFF000));
        JuntaB(s, 0x81, 0xFA, 0, 0x10, 0, 0, 0x72, 0); solta.Add(s.Count - 1);
        JuntaB(s, 0x8B, 0x54, 0x24, 0x28, 0x8B, 0x1A, 0x81, 0xFB, 0xED, 3, 0, 0, 0x74, 0); corta.Add(s.Count - 1);
        JuntaB(s, 0x81, 0xFB, 0xF8, 3, 0, 0, 0x74, 0); corta.Add(s.Count - 1);
        JuntaB(s, 0x83, 0xFB, 0x2B, 0x75, 0); solta.Add(s.Count - 1);
        JuntaB(s, 0x8B, 0x5A, 4, 0x85, 0xDB, 0x74, 0); corta.Add(s.Count - 1);
        JuntaB(s, 0x83, 0xFB, 8, 0x74, 0); corta.Add(s.Count - 1);
        JuntaB(s, 0x83, 0xFB, 0x0A, 0x75, 0); solta.Add(s.Count - 1);
        foreach (int f in corta) s[f] = (byte)(s.Count - (f + 1));
        JuntaB(s, 0xFF, 0x80, 0xD4, 2, 0, 0, 0x61, 0x9D, 0xC2, 4, 0);
        foreach (int f in solta) s[f] = (byte)(s.Count - (f + 1));
        s.AddRange(new byte[] { 0x83, 0xB8, 0, 2, 0, 0, 0 }); fim.Add(s.Count); s.AddRange(new byte[] { 0x74, 0, 0x3B, 0x88, 4, 2, 0, 0 }); fim.Add(s.Count);
        s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x54, 0x24, 0x28, 0x8B, 0x0A, 0x83, 0xF9, 0x06 }); int a = s.Count;
        s.AddRange(new byte[] { 0x75, 0, 0x83, 0xB8, 0, 2, 0, 0, 1 }); fim.Add(s.Count); s.AddRange(new byte[] { 0x75, 0, 0x81, 0x7A, 0x08, 0, 0x82, 0, 0 }); fim.Add(s.Count);
        s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x50, 0x0C, 0x89, 0x90, 0x18, 2, 0, 0, 0xC7, 0x80, 0, 2, 0, 0, 2, 0, 0, 0 }); fim.Add(s.Count); s.AddRange(new byte[] { 0xEB, 0 });
        s[a + 1] = (byte)(s.Count - (a + 2)); s.AddRange(new byte[] { 0x83, 0xF9, 0x3F, 0x74, 0x05, 0x83, 0xF9, 0x40 }); fim.Add(s.Count);
        s.AddRange(new byte[] { 0x75, 0, 0x83, 0xB8, 0, 2, 0, 0, 2 }); fim.Add(s.Count); s.AddRange(new byte[] { 0x72, 0, 0x83, 0xB8, 0x14, 2, 0, 0, 0 }); fim.Add(s.Count);
        s.AddRange(new byte[] { 0x75, 0, 0x89, 0x88, 0x14, 2, 0, 0 });
        foreach (int f in fim) s[f + 1] = (byte)(s.Count - (f + 2));
        s.AddRange(new byte[] { 0x61, 0x9D }); s.AddRange(ORIG_O); s.Add(0xE9);
        s.AddRange(BitConverter.GetBytes((int)((long)alvo + 6 - ((long)em + s.Count + 4)))); return s.ToArray();
    }
    // v1.6.47: desvio na funcao de dano do jogo (0x8B5E60). Com o parceiro na
    // mesma luta, o golpe no Kid (+0x2A8) ou no Butters (+0x2AC) vale +0x2B0
    // (metade): os inimigos dos dois PCs batem neles, e inteiro sairia em
    // dobro. O golpe que vem do parceiro (sinal 0x800) passa inteiro. +0x2B4
    // conta.
    static readonly byte[] ORIG_D = { 0x55, 0x8B, 0xEC, 0x0F, 0x57, 0xC0 };
    public volatile bool MetadeOn = false; bool desvioD = false; uint metaA = 0, metaB = 0;
    public static byte[] StubDano(uint h, uint em, uint alvo)
    {
        List<byte> s = new List<byte>(); List<int> fim = new List<int>();
        s.AddRange(new byte[] { 0x9C, 0x60, 0xB8 }); s.AddRange(BitConverter.GetBytes(h));
        s.AddRange(new byte[] { 0x3B, 0x88, 0xA8, 2, 0, 0, 0x74, 0x08, 0x3B, 0x88, 0xAC, 2, 0, 0 }); fim.Add(s.Count);
        s.AddRange(new byte[] { 0x75, 0, 0x8B, 0x54, 0x24, 0x28, 0xF6, 0x42, 0x29, 0x08 }); fim.Add(s.Count);
        s.AddRange(new byte[] { 0x75, 0, 0x83, 0x3A, 0 }); fim.Add(s.Count);
        s.AddRange(new byte[] { 0x7E, 0, 0xD9, 0x02, 0xD8, 0x88, 0xB0, 2, 0, 0, 0xD9, 0x1A, 0xFF, 0x80, 0xB4, 2, 0, 0 });
        foreach (int f in fim) s[f + 1] = (byte)(s.Count - (f + 2));
        s.AddRange(new byte[] { 0x61, 0x9D }); s.AddRange(ORIG_D); s.Add(0xE9);
        s.AddRange(BitConverter.GetBytes((int)((long)alvo + 6 - ((long)em + s.Count + 4)))); return s.ToArray();
    }
    void Metade(long now, uint a, uint b)
    {
        if (!MetadeOn || (a == metaA && b == metaB)) return;
        if ((a != 0) != (metaA != 0)) AnotaB(now, a != 0 ? "golpe dos inimigos no Kid e no Butters: metade" : "golpe dos inimigos: inteiro, metades=" + ReadU32(hdrQ + 0x2B4));
        metaA = a; metaB = b; WriteRaw(hdrQ + 0x2B0, BitConverter.GetBytes(0.5f)); WriteU32(hdrQ + 0x2A8, a); WriteU32(hdrQ + 0x2AC, b);
    }
    // v1.6.48: UM DE CADA VEZ. Desvio logo depois que o jogo ordena a fila das
    // vezes (0x80D621, edi = palco, fila em +0x1B8 de 16 em 16, +0x288 = quantos).
    // No convidado o Butters (que copia o host) joga antes do Kid: a ordem fica
    // host, convidado, inimigos nas duas telas. +0x2C0 liga, +0x2C4 = quem dos
    // dois jogou por ultimo (1 Kid, 2 Butters), +0x2C8 conta. So troca se o Kid
    // vai jogar e o ultimo nao foi o Butters: ninguem perde a vez.
    static readonly byte[] ORIG_F = { 0x8B, 0x8F, 0xBC, 1, 0, 0 };
    public static uint FILA_B = 0x80D621; public volatile bool OrdemOn = false; bool desvioF = false; uint ordAgora = 0;
    static void JuntaB(List<byte> s, params int[] v) { foreach (int x in v) s.Add((byte)x); }
    public static byte[] StubFila(uint h, uint em, uint alvo)
    {
        List<byte> s = new List<byte>(); List<int> fim = new List<int>(), prox = new List<int>();
        JuntaB(s, 0x9C, 0x60, 0xB8); s.AddRange(BitConverter.GetBytes(h));
        JuntaB(s, 0x83, 0xBF, 0x90, 2, 0, 0, 0, 0x75, 0x0A, 0xC7, 0x80, 0xC4, 2, 0, 0, 0, 0, 0, 0);
        JuntaB(s, 0x8B, 0x8F, 0x80, 2, 0, 0, 0x8B, 0x97, 0x84, 2, 0, 0);
        JuntaB(s, 0x3B, 0x8F, 0xF0, 0, 0, 0, 0x75, 0x12, 0x3B, 0x97, 0xF4, 0, 0, 0, 0x75, 0x0A, 0xC7, 0x80, 0xC4, 2, 0, 0, 1, 0, 0, 0);
        JuntaB(s, 0x3B, 0x8F, 0xF8, 0, 0, 0, 0x75, 0x12, 0x3B, 0x97, 0xFC, 0, 0, 0, 0x75, 0x0A, 0xC7, 0x80, 0xC4, 2, 0, 0, 2, 0, 0, 0);
        JuntaB(s, 0x83, 0xB8, 0xC0, 2, 0, 0, 0, 0x0F, 0x84); fim.Add(s.Count); JuntaB(s, 0, 0, 0, 0);
        JuntaB(s, 0x83, 0xB8, 0xC4, 2, 0, 0, 2, 0x0F, 0x84); fim.Add(s.Count); JuntaB(s, 0, 0, 0, 0);
        JuntaB(s, 0x8B, 0x8F, 0xF0, 0, 0, 0, 0x3B, 0x8F, 0xB8, 1, 0, 0, 0x0F, 0x85); fim.Add(s.Count); JuntaB(s, 0, 0, 0, 0);
        JuntaB(s, 0x8B, 0x8F, 0xF4, 0, 0, 0, 0x3B, 0x8F, 0xBC, 1, 0, 0, 0x0F, 0x85); fim.Add(s.Count); JuntaB(s, 0, 0, 0, 0);
        JuntaB(s, 0x8B, 0x9F, 0x88, 2, 0, 0, 0x8B, 0x8F, 0xF8, 0, 0, 0, 0x8B, 0x97, 0xFC, 0, 0, 0, 0xBE, 1, 0, 0, 0);
        int volta = s.Count;
        JuntaB(s, 0x3B, 0xF3, 0x0F, 0x83); fim.Add(s.Count); JuntaB(s, 0, 0, 0, 0);
        JuntaB(s, 0x8B, 0xEE, 0xC1, 0xE5, 4, 0x3B, 0x8C, 0x2F, 0xB8, 1, 0, 0, 0x75); prox.Add(s.Count); JuntaB(s, 0, 0x3B, 0x94, 0x2F, 0xBC, 1, 0, 0, 0x74, 3);
        foreach (int f in prox) s[f] = (byte)(s.Count - (f + 1));
        JuntaB(s, 0x46, 0xEB, (byte)(volta - (s.Count + 3)));
        JuntaB(s, 0x89, 0x8F, 0xB8, 1, 0, 0, 0x89, 0x97, 0xBC, 1, 0, 0);
        JuntaB(s, 0x8B, 0x8F, 0xF0, 0, 0, 0, 0x89, 0x8C, 0x2F, 0xB8, 1, 0, 0, 0x8B, 0x97, 0xF4, 0, 0, 0, 0x89, 0x94, 0x2F, 0xBC, 1, 0, 0, 0xFF, 0x80, 0xC8, 2, 0, 0);
        foreach (int f in fim) { byte[] d = BitConverter.GetBytes(s.Count - (f + 4)); for (int k = 0; k < 4; k++) s[f + k] = d[k]; }
        JuntaB(s, 0x61, 0x9D); s.AddRange(ORIG_F); s.Add(0xE9);
        s.AddRange(BitConverter.GetBytes((int)((long)alvo + 6 - ((long)em + s.Count + 4)))); return s.ToArray();
    }
    // So no convidado, com o host ligado e em batalha.
    void OrdemVez(long now)
    {
        if (!OrdemOn) return; AvisoB d = batDele; uint quer = !SouHost && TurnoOn && d != null && d.Host && d.Estado != 0 && now - d.Ms < 3000 ? 1u : 0u;
        if (quer == ordAgora) return; ordAgora = quer; WriteU32(hdrQ + 0x2C0, quer);
        AnotaB(now, quer == 1 ? "um de cada vez: aqui o Butters (host) joga antes do Kid" : "um de cada vez: ordem normal, trocas=" + ReadU32(hdrQ + 0x2C8));
    }
    // Mesmos dados do ataque do Kid (F9 do quebra-objeto).
    static byte[] GolpeQuebra(float dano)
    {
        byte[] b = new byte[0x64];
        Array.Copy(BitConverter.GetBytes(dano), 0, b, 0, 4);
        Array.Copy(BitConverter.GetBytes(0.5f), 0, b, 0x10, 4); Array.Copy(BitConverter.GetBytes(0.5f), 0, b, 0x14, 4);
        b[0x24] = 1; b[0x28] = 0x08; b[0x29] = 0x09; b[0x2C] = 2; b[0x40] = 1;
        return b;
    }
    public bool LigaQuebra()
    {
        byte[] af = ReadRaw(FILA_B, 6); if (af != null && af[0] == 0xE9 && af[5] == 0x90) { WriteRaw(FILA_B, ORIG_F); FlushInstructionCache(handle, new IntPtr(FILA_B), new IntPtr(6)); }
        byte[] ad = ReadRaw(0x8B5E60, 6); if (ad != null && ad[0] == 0xE9 && ad[5] == 0x90) { WriteRaw(0x8B5E60, ORIG_D); FlushInstructionCache(handle, new IntPtr(0x8B5E60), new IntPtr(6)); }
        if (!Same(ReadRaw(0x8B5E60, 12), DANO_Q) || ReadU32(VT_VIDA + 0x5C) != 0x8B5E60) return false;
        byte[] a = ReadRaw(ALVO_Q, 6);
        if (a != null && a[0] == 0xE9 && a[5] == 0x90) { WriteRaw(ALVO_Q, ORIG_Q); a = ReadRaw(ALVO_Q, 6); }
        if (!Same(a, ORIG_Q)) return false;
        long p = VirtualAllocEx(handle, IntPtr.Zero, 0x1000, 0x3000, 0x40).ToInt64(), c = VirtualAllocEx(handle, IntPtr.Zero, 0x1000, 0x3000, 0x40).ToInt64();
        if (p == 0 || c == 0) return false;
        byte[] s1 = StubQuebra((uint)p, (uint)c, (uint)ALVO_Q, VT_VIDA, VT_PORTA); if (s1.Length > 0x800 || !WriteRaw(c, s1)) return false;
        byte[] ao = ReadRaw(PORTA_ORD, 6); if (ao != null && ao[0] == 0xE9 && ao[5] == 0x90) { WriteRaw(PORTA_ORD, ORIG_O); FlushInstructionCache(handle, new IntPtr(PORTA_ORD), new IntPtr(6)); }
        PortaOn = Same(ReadRaw(0x8CF870, 12), MUDA_P) && ReadU32(VT_PORTA + 0x4C) == 0x8CF870;
        MissaoOn = Same(ReadRaw(0x8F4DB0, 6), MUDA_M) && Same(ReadRaw(0x8F5AC0, 6), MUDA_M) && ReadU32(VT_MISSAO + 0x54) == 0x8F4DB0 && ReadU32(VT_MISSAO + 0x58) == 0x8F5AC0;
        AmigoOn = MissaoOn && Same(ReadRaw(0x8F4F70, 9), DA_AMIGO) && ReadU32(VT_MISSAO + 0x48) == 0x8F4F70;
        GatilhoOn = ReadU32(VT_GATILHO + 0x54) == 0x763DC0 && Same(ReadRaw(ENTRA_GAT, 14), new byte[] { 0x55, 0x8B, 0xEC, 0x51, 0x56, 0x8B, 0xF1, 0x83, 0xBE, 0xCC, 0x01, 0, 0, 0 }) && ReadU32(VT_GATILHO + 0x48) == 0x7639B0 && ReadU32(VT_GATILHO + 0x44) == 0x7639A0 && Same(ReadRaw(0x7639A0, 7), new byte[] { 0x8B, 0x81, 0xCC, 0x01, 0, 0, 0xC3 }) && Same(ReadRaw(0x763DC0, 6), new byte[] { 0x55, 0x8B, 0xEC, 0x56, 0x8B, 0xF1 });
        BatalhaOn = Same(ReadRaw(COMECA_B, 14), INI_COMECA) && Same(ReadRaw(ACHA_B, 9), INI_ACHA) && Same(ReadRaw(ACHA_R, 9), INI_REG) && ReadU32(VT_PALCO + 0x44) == COMECA_B;
        CenaOn = ReadU32(VT_CENA + 0x48) == 0x859DE0 && Same(ReadRaw(0x859DE0, 7), new byte[] { 0x8B, 0x81, 0x48, 0x03, 0, 0, 0xC3 }) && Same(ReadRaw(TOCA_CENA, 15), new byte[] { 0x56, 0x8B, 0xF1, 0xE8, 0xD8, 0xD1, 0xFF, 0xFF, 0x83, 0xBE, 0xA8, 0x03, 0, 0, 0 });
        VidaOn = BatalhaOn && ReadU32(VT_VIDA + 0x84) == 0x8B3130 && Same(ReadRaw(0x8B3154, 8), new byte[] { 0x8B, 0x47, 0x28, 0xA9, 0, 0x08, 0, 0 }) && ReadU32(VT_PALCO + 0x5C) == 0x805E10 && Same(ReadRaw(0x805E10, 10), new byte[] { 0x33, 0xC0, 0x83, 0x79, 0x20, 0x0A, 0x0F, 0x94, 0xC0, 0xC3 });
        FimOn = VidaOn && Same(ReadRaw(CONFERE_B, 16), new byte[] { 0x56, 0x8B, 0xF1, 0x83, 0xBE, 0x9C, 0x02, 0, 0, 0, 0x74, 0x04, 0x33, 0xC0, 0x5E, 0xC3 });
        AliadoOn = VidaOn && ReadU32(VT_VIDA + 0x78) == 0x8B5CA0 && Same(ReadRaw(0x8B5CA0, 8), new byte[] { 0x55, 0x8B, 0xEC, 0xF3, 0x0F, 0x10, 0x41, 0x1C }) && Same(ReadRaw(0x734ED0, 13), new byte[] { 0x55, 0x8B, 0xEC, 0x83, 0x7D, 0x0C, 0, 0xF3, 0x0F, 0x10, 0x45, 0x08, 0x56 }) && Same(ReadRaw(LEVANTA, 17), new byte[] { 0x55, 0x8B, 0xEC, 0x56, 0x8B, 0xF1, 0x8B, 0x06, 0x8B, 0x50, 0x48, 0xFF, 0xD2, 0x85, 0xC0, 0x0F, 0x84 });
        TurnoOn = VidaOn && Same(ReadRaw(PORTA_ORD, 12), new byte[] { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x08, 0x53, 0x56, 0x57, 0x8B, 0x7D, 0x08 }) && Same(ReadRaw(POE_ALVO, 12), new byte[] { 0x55, 0x8B, 0xEC, 0x53, 0x8B, 0x5D, 0x0C, 0x56, 0x57, 0x8B, 0x7D, 0x08 });
        ForteOn = TurnoOn && Same(ReadRaw(CLIQUE, 13), new byte[] { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x2C, 0xA1, 0xF0, 0x59, 0xDB, 0x00, 0x33, 0xC5 }) && WriteRaw(c + 0x800, StubOrdem((uint)p, (uint)c + 0x800, PORTA_ORD));
        MaeOn = CenaOn && Same(ReadRaw(NPC_VAI, 20), INI_VAI) && Same(ReadRaw(NPC_FICA, 20), INI_VAI) && Same(ReadRaw(NPC_USA, 19), INI_USA) && Same(ReadRaw(MOVEL_CARGA, 16), INI_CARGA);
        PasseiaOn = Same(ReadRaw(NPC_PONTO, 14), INI_PONTO); PulaOn = PasseiaOn && Same(ReadRaw(NPC_VAI, 20), INI_VAI);
        hdrQ = p;
        byte[] j = { 0xE9, 0, 0, 0, 0, 0x90 }; Array.Copy(BitConverter.GetBytes((int)(c - (ALVO_Q + 5))), 0, j, 1, 4);
        QuebraOn = true;
        bool ok = WriteRaw(ALVO_Q, j) && Same(ReadRaw(ALVO_Q, 6), j);
        FlushInstructionCache(handle, new IntPtr(ALVO_Q), new IntPtr(6));
        if (ok && ForteOn)
        {
            byte[] jo = { 0xE9, 0, 0, 0, 0, 0x90 }; Array.Copy(BitConverter.GetBytes((int)(c + 0x800 - (PORTA_ORD + 5L))), 0, jo, 1, 4); desvioO = true;
            ok = WriteRaw(PORTA_ORD, jo) && Same(ReadRaw(PORTA_ORD, 6), jo); FlushInstructionCache(handle, new IntPtr(PORTA_ORD), new IntPtr(6));
        }
        MetadeOn = ok && AliadoOn && WriteRaw(c + 0xC00, StubDano((uint)p, (uint)c + 0xC00, 0x8B5E60));
        if (MetadeOn)
        {
            byte[] jd = { 0xE9, 0, 0, 0, 0, 0x90 }; Array.Copy(BitConverter.GetBytes((int)(c + 0xC00 - (0x8B5E60 + 5L))), 0, jd, 1, 4); desvioD = true; metaA = 0; metaB = 0;
            ok = WriteRaw(0x8B5E60, jd) && Same(ReadRaw(0x8B5E60, 6), jd); FlushInstructionCache(handle, new IntPtr(0x8B5E60), new IntPtr(6));
        }
        // Os 12 bytes antes sao a ordenacao (push, push, call 0xAB69C0).
        byte[] sf = StubFila((uint)p, (uint)c + 0xD00, FILA_B);
        OrdemOn = ok && TurnoOn && sf.Length <= 0x300 && Same(ReadRaw(FILA_B - 6, 18), new byte[] { 0x56, 0xE8, 0x9F, 0x93, 0x2A, 0, 0x8B, 0x8F, 0xBC, 1, 0, 0, 0x8B, 0x97, 0xB8, 1, 0, 0 }) && WriteRaw(c + 0xD00, sf);
        if (OrdemOn)
        {
            byte[] jf = { 0xE9, 0, 0, 0, 0, 0x90 }; Array.Copy(BitConverter.GetBytes((int)(c + 0xD00 - (FILA_B + 5L))), 0, jf, 1, 4); desvioF = true; ordAgora = 0;
            ok = WriteRaw(FILA_B, jf) && Same(ReadRaw(FILA_B, 6), jf); FlushInstructionCache(handle, new IntPtr(FILA_B), new IntPtr(6));
        }
        if (!ok) DesligaQuebra();
        return ok;
    }
    public bool DesligaQuebra()
    {
        if (!QuebraOn) return true;
        if (ForteOn) { if (ReadU32(hdrQ + 0x200) == 3) { WriteU32(hdrQ + 0x200, 5); Thread.Sleep(100); } WriteU32(hdrQ + 0x200, 0); }
        WriteU32(hdrQ + 0x2D0, 0); travaB = 0; WriteU32(hdrQ, 0); bool okO = true, okD = true, okF = true;
        if (desvioF) { WriteU32(hdrQ + 0x2C0, 0); okF = WriteRaw(FILA_B, ORIG_F) && Same(ReadRaw(FILA_B, 6), ORIG_F); FlushInstructionCache(handle, new IntPtr(FILA_B), new IntPtr(6)); if (okF) { desvioF = false; OrdemOn = false; } }
        if (desvioD) { WriteU32(hdrQ + 0x2A8, 0); WriteU32(hdrQ + 0x2AC, 0); okD = WriteRaw(0x8B5E60, ORIG_D) && Same(ReadRaw(0x8B5E60, 6), ORIG_D); FlushInstructionCache(handle, new IntPtr(0x8B5E60), new IntPtr(6)); if (okD) { desvioD = false; MetadeOn = false; } }
        if (desvioO) { okO = WriteRaw(PORTA_ORD, ORIG_O) && Same(ReadRaw(PORTA_ORD, 6), ORIG_O); FlushInstructionCache(handle, new IntPtr(PORTA_ORD), new IntPtr(6)); if (okO) desvioO = false; }
        bool ok = okO & okD & okF & WriteRaw(ALVO_Q, ORIG_Q) && Same(ReadRaw(ALVO_Q, 6), ORIG_Q);
        FlushInstructionCache(handle, new IntPtr(ALVO_Q), new IntPtr(6));
        if (ok) QuebraOn = false;
        return ok;
    }
    // 1 inteiro, 2 quebrado, 0 outra coisa.
    int EstadoObj(long v)
    {
        byte[] b = ReadRaw(v, 0x40);
        if (b == null || BitConverter.ToUInt32(b, 0) != VT_VIDA) return 0;
        float hp = BitConverter.ToSingle(b, 0x18); int e = BitConverter.ToInt32(b, 0x3C);
        return hp > 0 && e == 1 ? 1 : hp <= 0 && e == 4 ? 2 : 0;
    }
    // v1.6.21: caixa de correio, vaso e boneco de neve da rua sao iguais
    // aos outros objetos, mas sem "_dst_" no nome.
    static bool Quebravel(string n) { return n.IndexOf("_dst_") >= 0 || (n.StartsWith("s_") && (n.IndexOf("_mailbox_") >= 0 || n.IndexOf("_flower_pot_") >= 0 || n.IndexOf("_snowman_") >= 0)); }
    void ListaObjs(int area, long now)
    {
        Npc mae = null; Npc[] mv = new Npc[4]; List<Obj> l = new List<Obj>(); List<Gar> lg = new List<Gar>(); List<float> lp = new List<float>(); List<Gar> lc = new List<Gar>();
        uint tb = ReadU32(0x1F74CA8);
        byte[] tab = tb == 0 ? null : ReadRaw(tb, 1500 * 0x18);
        for (int i = 0; tab != null && i < 1500; i++)
        {
            long rec = BitConverter.ToUInt32(tab, i * 0x18);
            byte[] b = rec == 0 ? null : ReadRaw(rec, 0x80);
            if (b == null) continue;
            int q = 0x30; while (q < 0x60 && b[q] > 32 && b[q] < 127) q++;
            string nome = System.Text.Encoding.ASCII.GetString(b, 0x30, q - 0x30);
            if (nome == "_player_1") { kidId = BitConverter.ToUInt32(tab, i * 0x18 + 8); kidSer = BitConverter.ToUInt32(tab, i * 0x18 + 12); continue; }
            if (nome.StartsWith("c_") && (nome.IndexOf("_door_") >= 0 || nome.IndexOf("_trn_") >= 0) && ParseAreaCode(nome) == area) { lp.Add(BitConverter.ToSingle(b, 0x10)); lp.Add(BitConverter.ToSingle(b, 0x18)); }
            if (area == AREA_MAE) { int im = nome == "102_mrs_cartman" ? 4 : Array.IndexOf(MOVEIS, nome); if (im >= 0) { Npc z = new Npc { Rec = rec, Id = BitConverter.ToUInt32(tab, i * 0x18 + 8), Ser = BitConverter.ToUInt32(tab, i * 0x18 + 12), X = BitConverter.ToSingle(b, 0x10), Y = BitConverter.ToSingle(b, 0x18) }; if (im == 4) mae = z; else mv[im] = z; } }
            // v1.6.19: so anota baus e gavetas.
            if (nome.IndexOf("_cn_") >= 0 && ParseAreaCode(nome) == area)
            {
                long nc = BitConverter.ToUInt32(b, 0x60);
                for (int k = 0; k < 64 && nc != 0; k++)
                {
                    if (ReadU32(nc + 4) == 27) { if (ReadU32(nc) == VT_PORTA) { Gar c = new Gar { Nome = nome, No = nc, Tent = -9 }; foreach (Gar v in caixas) if (v.No == nc && v.Nome == nome) c = v; lc.Add(c); } break; }
                    nc = ReadU32(nc + 0x14);
                }
            }
            // v1.6.22: portoes tambem. v1.6.23: "_blk_" sao as garagens do Stan e
            // do Kyle. "_summon" nao se sabe o que e: fica fora.
            bool gar = nome.StartsWith("s_") && nome.IndexOf("_ocl_") >= 0 && nome.IndexOf("_summon") < 0;
            if ((!gar && !Quebravel(nome)) || ParseAreaCode(nome) != area) continue;
            long no = BitConverter.ToUInt32(b, 0x60);
            for (int k = 0; gar && k < 64 && no != 0; k++)
            {
                if (ReadU32(no + 4) == 27)
                {
                    if (ReadU32(no) != VT_PORTA) break;
                    Gar n = new Gar { Nome = nome, No = no, Desde = now };
                    foreach (Gar v in gars) if (v.No == no && v.Nome == nome) { n = v; break; }
                    lg.Add(n); break;
                }
                no = ReadU32(no + 0x14);
            }
            if (gar) continue;
            for (int k = 0; k < 64 && no != 0; k++)
            {
                if (ReadU32(no + 4) == 19)
                {
                    if (ReadU32(no) != VT_VIDA) break;
                    Obj n = new Obj { Nome = nome, Vida = no, Desde = now, Quebrado = EstadoObj(no) == 2 };
                    foreach (Obj v in objs) if (v.Vida == no && v.Nome == nome) { n = v; break; }
                    l.Add(n); break;
                }
                no = ReadU32(no + 0x14);
            }
        }
        objs = l; gars = lg; portasXY = lp; caixas = lc; maeNpc = mae; moveis = Array.IndexOf(mv, null) < 0 ? mv : null;
    }
    void Anota(long now, string t) { if (Quebras.Count < 2000) Quebras.Add("t=" + now + " " + t); }
    int PedeQuebra(Obj o)
    {
        // So com tudo rodando numa thread so do jogo.
        if (!QuebraOn || ReadU32(hdrQ + 12) < 60 || ReadU32(hdrQ + 8) != 1) return 0;
        if (EstadoObj(o.Vida) != 1) return 4;
        // v1.6.14: jogo parado (menu, carga) nao atende. Tenta depois.
        uint antes = ReadU32(hdrQ + 12); for (int i = 0; i < 5 && ReadU32(hdrQ + 12) == antes; i++) Thread.Sleep(100);
        if (ReadU32(hdrQ + 12) == antes || !PodeEscrever()) return 5;
        WriteRaw(hdrQ + 0x40, GolpeQuebra(Math.Max(1f, ReadF(o.Vida + 0x18))));
        WriteU32(hdrQ + 16, (uint)o.Vida);
        WriteU32(hdrQ + 20, 0xFFFFFFFF); WriteU32(hdrQ + 24, 0xFFFFFFFF);
        WriteU32(hdrQ, 1);
        for (int i = 0; i < 100 && running; i++) { Thread.Sleep(10); uint c = ReadU32(hdrQ); if (c == 3 || c == 4) return (int)c; }
        if (ReadU32(hdrQ) == 1) WriteU32(hdrQ, 0);
        return 5;
    }
    static byte[] PacoteQuebra(int area, List<string> nomes)
    {
        System.Text.StringBuilder sb = new System.Text.StringBuilder();
        foreach (string n in nomes) { if (sb.Length + n.Length > 1150) break; sb.Append(n).Append((char)10); }
        // 20 e 28 bytes sao pacotes de posicao nas versoes antigas.
        while (sb.Length + 8 == 20 || sb.Length + 8 == 28) sb.Append((char)10);
        byte[] t = System.Text.Encoding.ASCII.GetBytes(sb.ToString()), b = new byte[8 + t.Length];
        b[0] = 0x53; b[1] = 0x50; b[2] = 0x51; b[3] = 0x31;
        Array.Copy(BitConverter.GetBytes(area), 0, b, 4, 4); Array.Copy(t, 0, b, 8, t.Length);
        return b;
    }
    bool RecebeQuebra(byte[] b)
    {
        if (b.Length < 8 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x51 || b[3] != 0x31) return false;
        string[] n = System.Text.Encoding.ASCII.GetString(b, 8, b.Length - 8).Split(new char[] { (char)10 }, StringSplitOptions.RemoveEmptyEntries);
        lock (pedidosLock) { pedidos = new HashSet<string>(n); pedidosArea = BitConverter.ToInt32(b, 4); pedidosMs = clock.ElapsedMilliseconds; }
        return true;
    }
    // ===== MAE DO CARTMAN (v1.6.52) =====
    // O jogo sorteia em cada PC onde ela fica (122_n_mrs_cartman_spawn). O
    // host manda o movel em que ela esta e o convidado leva a dele pro mesmo,
    // com os comandos do jogo (kit muda-mae2). Pacote SPN1 (12 bytes): +4 e
    // host, +5 movel + 1 (0 = nao sei), +8 area.
    const int AREA_MAE = 10234;
    static readonly string[] MOVEIS = { "s_10234_ht_adult_sweep_00", "s_10234_ht_adult_use_back_00", "s_10234_ht_adult_mop_00", "s_10234_ht_adult_sit_couch_00" };
    static readonly string[] MAE_FAZ = { "varrendo", "lavando pratos", "passando pano", "no sofa" };
    public static uint NPC_VAI = 0x8AC580, NPC_FICA = 0x8AB640, NPC_USA = 0x8ABA80, MOVEL_CARGA = 0x85C4C0, VARS = 0x1FF8340;
    static readonly byte[] INI_VAI = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x28, 0xA1, 0xF0, 0x59, 0xDB, 0, 0x33, 0xC5, 0x89, 0x45, 0xFC, 0x56, 0x8B, 0x75, 0x0C };
    static readonly byte[] INI_USA = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x08, 0x56, 0x8B, 0x75, 0x0C, 0x8B, 0x46, 0x04, 0x8B, 0x0E, 0x6A, 0, 0x6A, 0x08 };
    static readonly byte[] INI_CARGA = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x0C, 0x53, 0x8B, 0xD9, 0x83, 0xBB, 0x48, 0x03, 0, 0, 0x05 };
    class Npc { public long Rec; public uint Id, Ser; public float X, Y; }
    class AvisoN { public bool Host; public int Onde, Area; public long Ms; }
    volatile AvisoN maeDele = null; Npc maeNpc = null; Npc[] moveis = null;
    public volatile bool MaeOn = false; public volatile int MaeFeitas = 0, MaeFalhas = 0;
    public List<string> Npcs = new List<string>();
    int maeLa = -2, maeQuer = -1, maeTent = 0; long maeDesde = 0, maeEnvio = -10000, maePedi = -10000, maeCarga = 0; bool maePend = false; string maeEspera = "";
    void AnotaN(long now, string s) { if (Npcs.Count < 2000) Npcs.Add(DateTime.Now.ToString("HH:mm:ss.fff") + " t=" + now + " " + s); }
    static string FazM(int i) { return i >= 0 && i < 4 ? MAE_FAZ[i] : "em outro lugar"; }
    static byte[] PacoteMae(bool host, int onde, int area) { byte[] b = new byte[12]; b[0] = 0x53; b[1] = 0x50; b[2] = 0x4E; b[3] = 0x31; b[4] = (byte)(host ? 1 : 0); b[5] = (byte)(onde + 1); Array.Copy(BitConverter.GetBytes(area), 0, b, 8, 4); return b; }
    bool RecebeMae(byte[] b)
    {
        if (b.Length != 12 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x4E || b[3] != 0x31) return false;
        if (b[5] <= 4) maeDele = new AvisoN { Host = b[4] == 1, Onde = b[5] - 1, Area = BitConverter.ToInt32(b, 8), Ms = clock.ElapsedMilliseconds };
        return true;
    }
    // O sofa leva ela ate um ponto 5 unidades ao lado: margem maior.
    int OndeMae()
    {
        Npc m = maeNpc; if (m == null || moveis == null || ReadU32(m.Rec) != 0xBFB3C4 || ReadU32(m.Rec + 0x68) != m.Id) return -1;
        float x = ReadF(m.Rec + 0x10), y = ReadF(m.Rec + 0x18), menor = 99999; int o = -1;
        for (int i = 0; i < 4; i++) { float e = Math.Abs(moveis[i].X - x) + Math.Abs(moveis[i].Y - y); if (e < menor && e < (i == 3 ? 7f : 2f)) { menor = e; o = i; } }
        return o;
    }
    bool ConversaPerto()
    {
        float x = ReadF(maeNpc.Rec + 0x10) - ReadF(recKid + 0x10), y = ReadF(maeNpc.Rec + 0x18) - ReadF(recKid + 0x18); if (Math.Abs(x) + Math.Abs(y) > 8f) return false;
        uint q = Math.Min(ReadU32(LISTAS + 0x3E * 20), 300);
        for (uint i = 0; i < q; i++)
        {
            long c = ItemL(0x3E, i); if (c == 0 || ReadU32(c) != VT_CENA || ReadU32(c + 0x10) != 4) continue; uint e = ReadU32(c + 0x348); if (e != 3 && e != 4) continue;
            byte[] b = ReadRaw(c + 0x18, 48); if (b != null && NomeDe(b, 0, 47).IndexOf(".dlg") > 0) return true;
        }
        return false;
    }
    void EsperaN(long now, string s) { if (s == maeEspera) return; maeEspera = s; if (s != "") AnotaN(now, "vou esperar: " + s); }
    void PoeSorteio(int n)
    {
        long t = ReadU32(VARS); uint q = ReadU32(VARS + 4); if (t == 0 || q == 0 || q > 20000) return; byte[] b = ReadRaw(t, (int)q * 0x38); if (b == null) return; uint c = Cod("122_n_mrs_cartman_spawn");
        for (int i = 0; i < q; i++) if (BitConverter.ToUInt32(b, i * 0x38 + 4) == c) { WriteF(t + i * 0x38 + 0x30, n); return; }
    }
    void CuidaMae(int area, long now)
    {
        if (!MaeOn || area != AREA_MAE || maeNpc == null || moveis == null) { if (maeLa != -2) AnotaN(now, "ela saiu de perto (outra area)"); maeLa = -2; maeQuer = -1; maeTent = 0; maeCarga = 0; maePend = false; maeEspera = ""; return; }
        int o = OndeMae(); if (o != maeLa) { AnotaN(now, "mae do Cartman aqui: " + FazM(o)); maeLa = o; maeDesde = now; }
        bool firme = now - maeDesde >= (o >= 0 ? 1000 : 3000);
        if (SouHost) { if (now - maeEnvio >= 500) { maeEnvio = now; byte[] p = PacoteMae(true, firme ? o : -1, area); udpSend.Send(p, p.Length); } return; }
        AvisoN d = maeDele; if (d == null || !d.Host || d.Onde < 0 || d.Area != area || now - d.Ms > 2000) return;
        if (d.Onde != maeQuer) { maeQuer = d.Onde; maeTent = 0; maeCarga = 0; maePend = false; maeEspera = ""; }
        if (o == maeQuer) { if (maePend && firme) { maePend = false; MaeFeitas++; AnotaN(now, "igual ao host: " + FazM(o)); lock (Avisos) Avisos.Enqueue("Mae do Cartman igual ao host: " + FazM(o)); } return; }
        if (!firme || maeTent >= 3 || now - maePedi < 1500) return;
        if (cvTocando || !KidLivre() || ConversaPerto()) { EsperaN(now, "cena, conversa ou Kid ocupado"); return; }
        if (!QuebraOn || ReadU32(hdrQ + 12) < 60 || ReadU32(hdrQ + 8) != 1) return;
        uint antes = ReadU32(hdrQ + 12); for (int i = 0; i < 5 && ReadU32(hdrQ + 12) == antes; i++) Thread.Sleep(100);
        if (ReadU32(hdrQ + 12) == antes || !PodeEscrever()) { EsperaN(now, "jogo parado ou porta"); return; }
        ListaObjs(area, now); if (maeNpc == null || moveis == null) return; EsperaN(now, "");
        Npc v = moveis[maeQuer]; long c = CompB(v.Rec, 0x3E); if (c == 0 || ReadU32(c) != VT_CENA) { maeTent = 3; MaeFalhas++; AnotaN(now, "movel sem animacao: " + FazM(maeQuer)); return; }
        uint e = ReadU32(c + 0x348);
        if (e == 0) { WriteU32(hdrQ + 0x10, (uint)c); WriteU32(hdrQ + 0x14, (uint)v.Rec); int rc = MandaB(15, 1000); e = ReadU32(c + 0x348); AnotaN(now, "carregar animacao de " + FazM(maeQuer) + ": resposta=" + rc + " estado=" + e); }
        if (e == 0 || e == 1) { if (maeCarga == 0) maeCarga = now; else if (now - maeCarga > 5000) { maeTent = 3; MaeFalhas++; AnotaN(now, "NAO MUDEI: a animacao nao carregou"); } return; }
        byte[] k = new byte[0x40]; uint[] w = { 16, 0, maeNpc.Id, maeNpc.Ser, v.Id, v.Ser };
        for (int i = 0; i < 6; i++) { Array.Copy(BitConverter.GetBytes(w[i]), 0, k, 4 * i, 4); Array.Copy(BitConverter.GetBytes(w[i]), 0, k, 0x20 + 4 * i, 4); }
        k[0x20] = 24; Array.Copy(BitConverter.GetBytes(1.0), 0, k, 0x38, 8); if (!WriteRaw(hdrQ + 0x2E0, k)) return;
        PoeSorteio(maeQuer); int r = MandaB(16, 1000); maeTent++; maePedi = now; maePend = true;
        AnotaN(now, "levei ela: " + FazM(o) + " > " + FazM(maeQuer) + " resposta=" + r + " jogo=" + ReadU32(hdrQ + 0x324) + "," + ReadU32(hdrQ + 0x328) + "," + ReadU32(hdrQ + 0x32C));
        if (maeTent >= 3) MaeFalhas++;
    }
    // ===== MORADORES DA RUA (v1.6.53) =====
    // Quando a rua carrega, 0x7AB610 sorteia quantos moradores e em quais
    // pontos. As 2 chamadas do numero ao acaso viram uma conta com o nome do
    // ponto, igual nos 2 PCs (kit rua-igual). Liga antes de carregar o save.
    public static long RUA_CONTA = 0x7AB637, RUA_ESCOLHE = 0x7AB72F, RUA_SORTE = 0x5032D0, RUA_PONTOS = 0x1F70FD0 + 0x31 * 20, RUA_TABELA = 0x1F74CA8;
    const uint SEMENTE_R = 0x53504B31; const string MARCA_R = "RUAIGUA1";
    public long RuaPag = 0; public volatile bool RuaOn = false; public string RuaErro = "";
    public uint RuaContas { get { return RuaPag == 0 ? 0 : ReadU32(RuaPag + 0x0C); } }
    static void R32(List<byte> s, long v) { s.AddRange(BitConverter.GetBytes((uint)v)); }
    static void MistR(List<byte> s)
    {
        JuntaB(s, 0x69, 0xC0); R32(s, 0x9E3779B1); JuntaB(s, 0x8B, 0xD0, 0xC1, 0xEA, 15, 0x33, 0xC2);
        JuntaB(s, 0x69, 0xC0); R32(s, 0x85EBCA77); JuntaB(s, 0x8B, 0xD0, 0xC1, 0xEA, 13, 0x33, 0xC2);
    }
    // cdecl (min,max); [ebp+0C] do sorteio = tipo de morador.
    static byte[] StubConta(long p)
    {
        List<byte> s = new List<byte>(); JuntaB(s, 0xFF, 0x05); R32(s, p + 0x0C);
        JuntaB(s, 0x8B, 0x4C, 0x24, 0x08, 0x2B, 0x4C, 0x24, 0x04, 0x7F, 0x05, 0x8B, 0x44, 0x24, 0x04, 0xC3, 0x41, 0xA1); R32(s, p + 8);
        JuntaB(s, 0x33, 0x45, 0x0C); MistR(s); JuntaB(s, 0x33, 0xD2, 0xF7, 0xF1, 0x8B, 0xC2, 0x03, 0x44, 0x24, 0x04, 0xC3); return s.ToArray();
    }
    // cdecl (0,ultimo): lugar, na lista [ebp-84h], do ponto com a menor conta.
    static byte[] StubEscolhe(long p, long pontos)
    {
        List<byte> s = new List<byte>(); JuntaB(s, 0xFF, 0x05); R32(s, p + 0x10);
        JuntaB(s, 0x8B, 0x4C, 0x24, 0x08, 0x53, 0x56, 0x57, 0x8B, 0xF9, 0x83, 0xCB, 0xFF); int volta = s.Count;
        JuntaB(s, 0x8B, 0x84, 0x8D); R32(s, 0xFFFFFF7C); JuntaB(s, 0x8B, 0x15); R32(s, pontos);
        JuntaB(s, 0x8B, 0x04, 0x82, 0x8B, 0x40, 0x0C, 0x8B, 0x40, 0x50, 0x33, 0x05); R32(s, p + 8); MistR(s);
        JuntaB(s, 0x3B, 0xC3, 0x77, 0x04, 0x8B, 0xD8, 0x8B, 0xF9, 0x49, 0x79, volta - (s.Count + 11));
        JuntaB(s, 0x8B, 0xC7, 0x5F, 0x5E, 0x5B, 0xC3); return s.ToArray();
    }
    // ----- Inimigos da rua (v1.6.54) -----
    // 0x7AC780(rua) sorteia os elfos com chance de 32%, espera e uma rua por
    // vez, e isso muda em cada PC. O desvio da chamada decide antes: se o
    // parceiro esta com a rua carregada, copia o que ele tem; senao, conta com
    // a rua, a semente e a janela de 5 minutos do host. Se sim, chama o sorteio
    // do jogo com o caminho livre e devolve os valores; se nao, nem chama.
    // Pagina: +14 vezes, +18 janela, +1C sim, +20 copiadas, +200 lista.
    public static long ELFO_LUGAR = 0x7ACACD, ELFO_SORTE = 0x7AC780, ELFO_CEL = 0x714620, ELFO_CHANCE = 0xCF7F54, ELFO_RUA = 0xCF7F58, ELFO_ESPERA = 0x1FFE098, ELFO_VEZES = 0x1FFE0A0;
    static readonly byte[] INI_ELFO = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x20, 0x8B, 0x45, 0x08, 0x56, 0x8B, 0xB0, 0x0C, 0x01, 0, 0 };
    public volatile bool ElfoOn = false; public volatile int ElfosIguais = 0, ElfosDif = 0;
    public uint ElfoVezes { get { return RuaPag == 0 ? 0 : ReadU32(RuaPag + 0x14); } } public uint ElfoSim { get { return RuaPag == 0 ? 0 : ReadU32(RuaPag + 0x1C); } } public uint ElfoCopias { get { return RuaPag == 0 ? 0 : ReadU32(RuaPag + 0x20); } }
    static byte[] StubElfo(long p)
    {
        List<byte> s = new List<byte>(); JuntaB(s, 0x53, 0x56, 0x8B, 0x74, 0x24, 0x0C, 0xFF, 0x05); R32(s, p + 0x14);
        JuntaB(s, 0xFF, 0xB6, 0x38, 1, 0, 0, 0xFF, 0xB6, 0x3C, 1, 0, 0, 0xB9); R32(s, ELFO_CEL); JuntaB(s, 0xFF, 0xD1, 0x83, 0xC4, 8, 0x8B, 0xD8);
        JuntaB(s, 0x8B, 0x0D); R32(s, p + 0x200); int volta = s.Count;
        JuntaB(s, 0x49, 0x78, 0); int j1 = s.Count - 1; JuntaB(s, 0x39, 0x1C, 0xCD); R32(s, p + 0x204); JuntaB(s, 0x75, volta - (s.Count + 2));
        JuntaB(s, 0x8B, 0x04, 0xCD); R32(s, p + 0x208); JuntaB(s, 0xFF, 0x05); R32(s, p + 0x20); JuntaB(s, 0xEB, 0); int j2 = s.Count - 1;
        s[j1] = (byte)(s.Count - (j1 + 1)); JuntaB(s, 0x8B, 0xC3, 0x33, 0x05); R32(s, p + 8); JuntaB(s, 0x33, 0x05); R32(s, p + 0x18); MistR(s);
        JuntaB(s, 0x33, 0xD2, 0xB9, 100, 0, 0, 0, 0xF7, 0xF1, 0x33, 0xC0, 0x3B, 0x15); R32(s, ELFO_CHANCE); JuntaB(s, 0x0F, 0x96, 0xC0);
        s[j2] = (byte)(s.Count - (j2 + 1)); JuntaB(s, 0x85, 0xC0, 0x74, 0); int j3 = s.Count - 1; JuntaB(s, 0xFF, 0x05); R32(s, p + 0x1C);
        foreach (long v in new long[] { ELFO_ESPERA, ELFO_VEZES, ELFO_CHANCE, ELFO_RUA }) { JuntaB(s, 0xFF, 0x35); R32(s, v); }
        JuntaB(s, 0x33, 0xC0, 0xA3); R32(s, ELFO_ESPERA); JuntaB(s, 0xA3); R32(s, ELFO_VEZES);
        JuntaB(s, 0xC7, 0x05); R32(s, ELFO_CHANCE); R32(s, 99); JuntaB(s, 0xC7, 0x05); R32(s, ELFO_RUA); R32(s, 0xFFFFFFFF);
        JuntaB(s, 0x56, 0xB9); R32(s, ELFO_SORTE); JuntaB(s, 0xFF, 0xD1, 0x83, 0xC4, 4);
        JuntaB(s, 0x58, 0x83, 0x3D); R32(s, ELFO_RUA); JuntaB(s, 0xFF, 0x75, 5, 0xA3); R32(s, ELFO_RUA);
        foreach (long v in new long[] { ELFO_CHANCE, ELFO_VEZES, ELFO_ESPERA }) { JuntaB(s, 0x8F, 0x05); R32(s, v); }
        if (s.Count - (j3 + 1) > 127) throw new Exception("StubElfo"); s[j3] = (byte)(s.Count - (j3 + 1)); JuntaB(s, 0x5E, 0x5B, 0xC3); return s.ToArray();
    }
    bool LigaElfo(long p)
    {
        long d = DestinoR(ELFO_LUGAR); if (d != ELFO_SORTE && d != p + 0x300) return false;
        if (!Same(ReadRaw(ELFO_SORTE, 16), INI_ELFO)) return false;
        if (!WriteRaw(p + 0x14, new byte[16]) || !WriteRaw(p + 0x200, new byte[4])) return false; EpocaRua();
        if (d == ELFO_SORTE) { byte[] se = StubElfo(p); if (se.Length > 0x200 || !WriteRaw(p + 0x300, se)) return false; FlushInstructionCache(handle, new IntPtr(p), new IntPtr(0x500)); }
        ElfoOn = true; if (!WriteRaw(ELFO_LUGAR + 1, RelR(ELFO_LUGAR, p + 0x300))) { DesligaElfo(); return false; }
        FlushInstructionCache(handle, new IntPtr(ELFO_LUGAR), new IntPtr(5)); return true;
    }
    bool DesligaElfo()
    {
        if (!ElfoOn) return true; bool ok = WriteRaw(ELFO_LUGAR + 1, RelR(ELFO_LUGAR, ELFO_SORTE)); FlushInstructionCache(handle, new IntPtr(ELFO_LUGAR), new IntPtr(5));
        if (ok) ElfoOn = false; return ok && DestinoR(ELFO_LUGAR) == ELFO_SORTE;
    }
    // O convidado usa a janela do host, pra relogio diferente nao atrapalhar.
    class AvisoR { public bool Host; public int Janela; public Dictionary<uint, bool> Ruas = new Dictionary<uint, bool>(); public long Ms; }
    volatile AvisoR ruaDele = null; uint janelaR = 0; long elfoMs = -10000; string elfoLista = ""; Dictionary<string, string> elfoDisse = new Dictionary<string, string>();
    public void EpocaRua()
    {
        if (RuaPag == 0 && !RuaOn) return; AvisoR d = ruaDele; bool vale = d != null && d.Host && !SouHost && clock.ElapsedMilliseconds - d.Ms < 5000;
        uint j = vale ? (uint)d.Janela : (uint)(DateTime.UtcNow.Ticks / 3000000000L); if (j == janelaR) return; if (WriteRaw(RuaPag + 0x18, BitConverter.GetBytes(j))) janelaR = j;
    }
    static byte[] PacoteRua(bool host, int janela, Dictionary<uint, bool> ruas)
    {
        int n = Math.Min(ruas.Count, 24), i = 0; byte[] b = new byte[12 + 8 * n]; b[0] = 0x53; b[1] = 0x50; b[2] = 0x52; b[3] = 0x31; b[4] = (byte)(host ? 1 : 0); b[5] = (byte)n; Array.Copy(BitConverter.GetBytes(janela), 0, b, 8, 4);
        foreach (KeyValuePair<uint, bool> k in ruas) { if (i >= n) break; Array.Copy(BitConverter.GetBytes(k.Key), 0, b, 12 + 8 * i, 4); b[16 + 8 * i] = (byte)(k.Value ? 1 : 0); i++; } return b;
    }
    public bool RecebeRua(byte[] b)
    {
        if (b.Length < 12 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x52 || b[3] != 0x31) return false; if (b[5] > 24 || b.Length != 12 + 8 * b[5]) return true;
        AvisoR d = new AvisoR { Host = b[4] == 1, Janela = BitConverter.ToInt32(b, 8), Ms = clock.ElapsedMilliseconds }; for (int i = 0; i < b[5]; i++) d.Ruas[BitConverter.ToUInt32(b, 12 + 8 * i)] = b[16 + 8 * i] == 1; ruaDele = d; return true;
    }
    // aqui: rua carregada > tem elfo vivo. Conta como sem quando foram vencidos.
    void CuidaElfos(long now, Dictionary<uint, bool> aqui, Dictionary<uint, string> nomes)
    {
        if (!ElfoOn) return; EpocaRua(); AvisoR d = ruaDele; if (d != null && now - d.Ms > 120000) d = null;
        if (now - elfoMs >= 900 && udpSend != null) { elfoMs = now; byte[] p = PacoteRua(SouHost, (int)janelaR, aqui); udpSend.Send(p, p.Length); }
        string l = ""; if (d != null) foreach (KeyValuePair<uint, bool> k in d.Ruas) l += k.Key.ToString("X8") + (k.Value ? "1" : "0");
        if (l != elfoLista)
        {
            int n = d == null ? 0 : d.Ruas.Count, i = 0; byte[] b = new byte[4 + 8 * n]; Array.Copy(BitConverter.GetBytes(n), b, 4);
            if (d != null) foreach (KeyValuePair<uint, bool> k in d.Ruas) { Array.Copy(BitConverter.GetBytes(k.Key), 0, b, 4 + 8 * i, 4); b[8 + 8 * i] = (byte)(k.Value ? 1 : 0); i++; }
            if (WriteRaw(RuaPag + 0x200, new byte[4]) && WriteRaw(RuaPag + 0x200, b)) elfoLista = l;
        }
        foreach (string r in new List<string>(elfoDisse.Keys)) if (!nomes.ContainsValue(r)) elfoDisse.Remove(r);
        if (d == null || now - d.Ms > 5000) return;
        foreach (KeyValuePair<uint, bool> k in aqui)
        {
            bool la; if (!d.Ruas.TryGetValue(k.Key, out la)) continue; string r = nomes[k.Key], s = "aqui=" + (k.Value ? "sim" : "nao") + " la=" + (la ? "sim" : "nao"), a; if (elfoDisse.TryGetValue(r, out a) && a == s) continue;
            elfoDisse[r] = s; if (la == k.Value) ElfosIguais++; else ElfosDif++; AnotaN(now, "elfos na rua " + r + ": " + s + (la == k.Value ? " IGUAL" : " DIFERENTE"));
        }
    }
    // ----- Quem passeia (v1.6.55) -----
    // O host conta pra onde vai cada morador que anda. No convidado, se ele
    // esta longe do lugar do host, o proprio jogo manda ele andar ate o ponto
    // pra onde o do host vai (ai_move_to_patrol_point) e continuar no mesmo
    // sentido. Ninguem e teleportado. So na mesma rua.
    public static uint NPC_PONTO = 0x8ABFD0, VT_CABECA = 0xBD6594, VT_PASSEIA = 0xBFFDFC;
    static readonly byte[] INI_PONTO = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x08, 0x56, 0x8B, 0x75, 0x0C, 0x8B, 0x46, 0x04, 0x8B };
    public volatile bool PasseiaOn = false; public volatile int PasseiaPedidos = 0, PasseiaIguais = 0, PasseiaFalhas = 0;
    class PontoH { public uint Hash; public string Nome; public float X, Y; }
    class Anda { public long Comp; public uint Quem, Alvo, Dir; public ulong Ch; public float X, Y; public string Nome, Rua; }
    class AvisoP { public bool Host; public int Area; public List<Anda> L = new List<Anda>(); public long Ms; }
    class SegueP { public bool Longe, Visto; public int Falhas; public long Pedi = -10000, Disse = -100000, Pulei = -100000, Desde; } long passeiaMs = -10000; public volatile bool PulaOn = false; public volatile int PasseiaPulos = 0;
    volatile AvisoP passeiaDele = null; Dictionary<ulong, PontoH> ruaHts = new Dictionary<ulong, PontoH>(); Dictionary<ulong, SegueP> segueP = new Dictionary<ulong, SegueP>();
    List<Anda> LePasseio()
    {
        List<Anda> l = new List<Anda>(); uint q = Math.Min(ReadU32(LISTAS + 0x26 * 20), 600);
        for (uint i = 0; i < q; i++)
        {
            long c = ItemL(0x26, i); if (c == 0) continue; byte[] b = ReadRaw(c, 0x70); if (b == null || BitConverter.ToUInt32(b, 0) != VT_CABECA || BitConverter.ToUInt32(b, 0x10) != 4) continue;
            PontoR p; if (!ruaPontos.TryGetValue(BitConverter.ToUInt64(b, 0x50), out p) || p.Tipo != 2) continue;
            long r = BitConverter.ToUInt32(b, 0x0C); byte[] n = ReadRaw(r, 0x70); if (n == null || BitConverter.ToUInt32(n, 0) != 0xBFB3C4) continue;
            Anda a = new Anda { Comp = c, Quem = p.Hash, Ch = BitConverter.ToUInt64(n, 0x68), X = BitConverter.ToSingle(n, 0x10), Y = BitConverter.ToSingle(n, 0x18), Nome = p.Rua + " " + p.Nome, Rua = p.Rua, Dir = ReadU32(c + 0x354) };
            long y = BitConverter.ToUInt32(b, 0x68); if (y != 0) y = ReadU32(y + 8); if (y != 0) y = ReadU32(y + 8); byte[] e = y == 0 ? null : ReadRaw(y, 0x78); PontoH h;
            if (e != null && BitConverter.ToUInt32(e, 0) == VT_PASSEIA && ruaHts.TryGetValue(BitConverter.ToUInt64(e, 0x70), out h)) a.Alvo = h.Hash;
            if (!float.IsNaN(a.X) && !float.IsNaN(a.Y)) l.Add(a);
        }
        return l;
    }
    static byte[] PacotePasseio(bool host, int area, List<Anda> l)
    {
        int n = Math.Min(l.Count, 16); byte[] b = new byte[12 + 20 * n]; b[0] = 0x53; b[1] = 0x50; b[2] = 0x57; b[3] = 0x31; b[4] = (byte)(host ? 1 : 0); b[5] = (byte)n; Array.Copy(BitConverter.GetBytes(area), 0, b, 8, 4);
        for (int i = 0; i < n; i++) { int o = 12 + 20 * i; Array.Copy(BitConverter.GetBytes(l[i].Quem), 0, b, o, 4); Array.Copy(BitConverter.GetBytes(l[i].Alvo), 0, b, o + 4, 4); Array.Copy(BitConverter.GetBytes(l[i].X), 0, b, o + 8, 4); Array.Copy(BitConverter.GetBytes(l[i].Y), 0, b, o + 12, 4); Array.Copy(BitConverter.GetBytes(l[i].Dir), 0, b, o + 16, 4); }
        return b;
    }
    public bool RecebePasseio(byte[] b)
    {
        if (b.Length < 12 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x57 || b[3] != 0x31) return false; if (b[5] > 16 || b.Length != 12 + 20 * b[5]) return true;
        AvisoP d = new AvisoP { Host = b[4] == 1, Area = BitConverter.ToInt32(b, 8), Ms = clock.ElapsedMilliseconds };
        for (int i = 0; i < b[5]; i++) { int o = 12 + 20 * i; Anda a = new Anda { Quem = BitConverter.ToUInt32(b, o), Alvo = BitConverter.ToUInt32(b, o + 4), X = BitConverter.ToSingle(b, o + 8), Y = BitConverter.ToSingle(b, o + 12), Dir = BitConverter.ToUInt32(b, o + 16) }; if (a.Dir <= 1 && !float.IsNaN(a.X) && !float.IsNaN(a.Y)) d.L.Add(a); }
        passeiaDele = d; return true;
    }
    string NomeH(uint h) { foreach (PontoH p in ruaHts.Values) if (p.Hash == h) return p.Nome; return h.ToString("X8"); }
    // Ponto do caminho (s_rua_ht_walk_NN) mais perto de (x,y). Com 'pra', so
    // vale ponto que fica pro lado do host, visto de quem vai andar.
    ulong PontoPerto(string rua, float x, float y, Anda pra)
    {
        ulong m = 0; float menor = 99999; string com = "s_" + rua + "_ht_walk_";
        foreach (KeyValuePair<ulong, PontoH> k in ruaHts)
        {
            if (!k.Value.Nome.StartsWith(com)) continue; if (pra != null && (k.Value.X - pra.X) * (x - pra.X) + (k.Value.Y - pra.Y) * (y - pra.Y) <= 0) continue;
            float f = Math.Abs(k.Value.X - x) + Math.Abs(k.Value.Y - y); if (f < menor) { menor = f; m = k.Key; }
        }
        return m;
    }
    PontoH AchaH(uint hash, out ulong ch) { foreach (KeyValuePair<ulong, PontoH> k in ruaHts) if (hash != 0 && k.Value.Hash == hash) { ch = k.Key; return k.Value; } ch = 0; return null; }
    static bool VaiPra(Anda a, PontoH p, float x, float y) { return p != null && (p.X - a.X) * (x - a.X) + (p.Y - a.Y) * (y - a.Y) > 0; }
    bool MandaPasseio(Anda a, ulong alvo, uint dir, bool pula)
    {
        if (!QuebraOn || ReadU32(hdrQ + 12) < 60 || ReadU32(hdrQ + 8) != 1) return false;
        uint antes = ReadU32(hdrQ + 12); for (int i = 0; i < 5 && ReadU32(hdrQ + 12) == antes; i++) Thread.Sleep(100);
        if (ReadU32(hdrQ + 12) == antes || !PodeEscrever() || ReadU32(a.Comp) != VT_CABECA || ReadU32(a.Comp + 0x10) != 4) return false;
        byte[] w = new byte[0x28]; w[0] = 16; Array.Copy(BitConverter.GetBytes(a.Ch), 0, w, 8, 8); Array.Copy(BitConverter.GetBytes(alvo), 0, w, 16, 8);
        Array.Copy(BitConverter.GetBytes((uint)a.Comp), 0, w, 0x1C, 4); Array.Copy(BitConverter.GetBytes(dir), 0, w, 0x20, 4); w[0x24] = (byte)(pula ? 1 : 0);
        return WriteRaw(hdrQ + 0x330, w) && MandaB(17, 1000) == 3;
    }
    // Longe: anda NA DIRECAO do do host ate os dois se encontrarem, e ai segue
    // o mesmo destino e sentido. Se os dois lugares estao fora da tela do Kid
    // daqui (mais de 45), pula direto pro ponto do caminho mais perto.
    void CuidaPasseio(long now)
    {
        if (!RuaOn || !PasseiaOn || udpSend == null || now - passeiaMs < 400) return; passeiaMs = now; int area = MyAreaCode; string rua = area.ToString();
        List<Anda> l = LePasseio(); l.RemoveAll(delegate(Anda o) { return o.Rua != rua; });
        if (SouHost) { byte[] p = PacotePasseio(true, area, l); udpSend.Send(p, p.Length); return; }
        AvisoP d = passeiaDele; if (d == null || !d.Host || d.Area != area || now - d.Ms > 2000 || cvTocando) return;
        HashSet<ulong> tem = new HashSet<ulong>(); float kx = ReadF(recKid + 0x10), ky = ReadF(recKid + 0x18);
        foreach (Anda a in l)
        {
            tem.Add(a.Ch); Anda h = null; foreach (Anda o in d.L) if (o.Quem == a.Quem) h = o; if (h == null) continue;
            SegueP s; if (!segueP.TryGetValue(a.Ch, out s)) segueP[a.Ch] = s = new SegueP(); if (s.Falhas >= 4) { if (now - s.Pedi < 30000) continue; s.Falhas = 0; }
            float f = Math.Abs(a.X - h.X) + Math.Abs(a.Y - h.Y); bool era = s.Longe, par = a.Alvo == h.Alvo && a.Dir == h.Dir; if (f > 20f) s.Longe = true; else if (f < 8f && par) s.Longe = false;
            if (!s.Visto || now - s.Disse >= 10000) { s.Visto = true; s.Disse = now; AnotaN(now, "passeia " + a.Nome + ": distancia do host=" + f.ToString("F1") + " aqui vai pra " + NomeH(a.Alvo) + " la vai pra " + NomeH(h.Alvo)); }
            if (era && !s.Longe) { PasseiaIguais++; AnotaN(now, "passeia " + a.Nome + ": chegou perto do host, distancia=" + f.ToString("F1") + " em " + ((now - s.Desde) / 1000f).ToString("F1") + " s"); }
            if (!era && s.Longe) s.Desde = now; if (!s.Longe) continue;
            ulong aCh, hCh; PontoH aP = AchaH(a.Alvo, out aCh), hP = AchaH(h.Alvo, out hCh); ulong alvo = 0; uint dir = h.Dir; bool pula = false; string que = "";
            float ka = Math.Abs(a.X - kx) + Math.Abs(a.Y - ky), kh = Math.Abs(h.X - kx) + Math.Abs(h.Y - ky);
            if (f > 25f && ka > 45f && kh > 45f && PulaOn && now - s.Pulei > 10000)
            {
                alvo = PontoPerto(a.Rua, h.X, h.Y, null); PontoH t; if (alvo != 0 && ruaHts.TryGetValue(alvo, out t) && Math.Abs(t.X - kx) + Math.Abs(t.Y - ky) > 45f && Math.Abs(t.X - h.X) + Math.Abs(t.Y - h.Y) < f) { pula = true; que = "fora da tela, levei pra perto do host: "; } else alvo = 0;
            }
            if (alvo == 0)
            {
                if (aP == null || now - s.Pedi < (f < 10f ? 400 : 1500)) continue;
                if (f < 10f) { if (hP == null || par) continue; alvo = hCh; que = "encontrou o do host, segue junto: "; }
                else
                {
                    if (VaiPra(a, aP, h.X, h.Y)) continue;
                    alvo = PontoPerto(a.Rua, h.X, h.Y, a); if (alvo == 0) alvo = hCh; if (alvo == 0) continue;
                    if (hP != null && VaiPra(h, hP, a.X, a.Y)) dir = 1 - h.Dir; que = "vai ao encontro do do host: ";
                }
            }
            if (!MandaPasseio(a, alvo, dir, pula)) return; s.Pedi = now; if (pula) { s.Pulei = now; PasseiaPulos++; } else PasseiaPedidos++;
            PontoH q; string nome = ruaHts.TryGetValue(alvo, out q) ? q.Nome : "?"; bool foi = false; float fica = f;
            for (int i = 0; i < 10 && !foi && running; i++) { Thread.Sleep(100); foreach (Anda o in LePasseio()) if (o.Ch == a.Ch) { fica = Math.Abs(o.X - h.X) + Math.Abs(o.Y - h.Y); if (pula ? fica < f - 5f : q != null && o.Alvo == q.Hash) foi = true; } }
            if (foi) s.Falhas = 0; else { s.Falhas++; PasseiaFalhas++; }
            AnotaN(now, "passeia " + a.Nome + ": distancia=" + f.ToString("F1") + " do Kid=" + ka.ToString("F0") + ", " + que + NomeH(a.Alvo) + " > " + nome + (dir == 0 ? " (ida)" : " (volta)") + (pula ? " agora=" + fica.ToString("F1") : "") + (foi ? " OK" : " NAO MUDOU, falhas=" + s.Falhas));
        }
        foreach (ulong k in new List<ulong>(segueP.Keys)) if (!tem.Contains(k)) segueP.Remove(k);
    }
    static byte[] RelR(long de, long para) { return BitConverter.GetBytes((int)(para - (de + 5))); }
    long DestinoR(long a) { byte[] b = ReadRaw(a, 5); return b == null || b[0] != 0xE8 ? 0 : (a + 5 + BitConverter.ToInt32(b, 1)) & 0xFFFFFFFFL; }
    bool NossoR(long a, int o) { byte[] b = a < 0x10000 ? null : ReadRaw(a - o, 8); return b != null && Encoding.ASCII.GetString(b) == MARCA_R; }
    public bool LigaRua()
    {
        long c = DestinoR(RUA_CONTA), e = DestinoR(RUA_ESCOLHE); bool nc = NossoR(c, 0x40), ne = NossoR(e, 0x100); long p = 0;
        if (!(c == RUA_SORTE || nc) || !(e == RUA_SORTE || ne)) { RuaErro = "codigo do jogo diferente"; return false; }
        if (nc) p = c - 0x40; else if (ne) p = e - 0x100;
        if (p == 0)
        {
            p = VirtualAllocEx(handle, IntPtr.Zero, 0x1000, 0x3000, 0x40).ToInt64(); if (p == 0) { RuaErro = "sem memoria"; return false; }
            byte[] sc = StubConta(p), se = StubEscolhe(p, RUA_PONTOS);
            if (sc.Length > 0xC0 || se.Length > 0x100 || !WriteRaw(p, Encoding.ASCII.GetBytes(MARCA_R)) || !WriteRaw(p + 0x40, sc) || !WriteRaw(p + 0x100, se)) { RuaErro = "nao gravou"; return false; }
        }
        byte[] ini = new byte[12]; Array.Copy(BitConverter.GetBytes(SEMENTE_R), ini, 4); if (!WriteRaw(p + 8, ini)) { RuaErro = "nao gravou"; return false; }
        FlushInstructionCache(handle, new IntPtr(p), new IntPtr(0x200)); RuaPag = p;
        // Quem ja estava carregado foi sorteado sem a conta.
        ruaVelhos.Clear(); byte[] t = TabelaR(); for (int i = 0; t != null && i < 1500; i++) if (BitConverter.ToUInt32(t, i * 0x18) != 0) ruaVelhos.Add(BitConverter.ToUInt64(t, i * 0x18 + 8));
        RuaOn = true; if (!WriteRaw(RUA_CONTA + 1, RelR(RUA_CONTA, p + 0x40)) || !WriteRaw(RUA_ESCOLHE + 1, RelR(RUA_ESCOLHE, p + 0x100))) { DesligaRua(); RuaErro = "nao gravou"; return false; }
        FlushInstructionCache(handle, new IntPtr(RUA_CONTA), new IntPtr(0x100)); LigaElfo(p); return true;
    }
    // A pagina fica alocada (4 KB) de proposito: o jogo pode estar dentro dela.
    public bool DesligaRua()
    {
        if (!RuaOn) return true; if (!DesligaElfo()) return false;
        bool ok = WriteRaw(RUA_CONTA + 1, RelR(RUA_CONTA, RUA_SORTE)) & WriteRaw(RUA_ESCOLHE + 1, RelR(RUA_ESCOLHE, RUA_SORTE)); FlushInstructionCache(handle, new IntPtr(RUA_CONTA), new IntPtr(0x100));
        if (ok) RuaOn = false; return ok && DestinoR(RUA_CONTA) == RUA_SORTE && DestinoR(RUA_ESCOLHE) == RUA_SORTE;
    }
    // Daqui pra baixo so le: anota quem foi escolhido em cada rua (NPCS.txt).
    class PontoR { public long Comp; public string Nome, Rua; public uint Tipo, Cel, Hash; public bool Velho; }
    HashSet<ulong> ruaVelhos = new HashSet<ulong>(), ruaOutros = new HashSet<ulong>(); Dictionary<ulong, PontoR> ruaPontos = new Dictionary<ulong, PontoR>();
    Dictionary<string, string> ruaVi = new Dictionary<string, string>(), ruaDisse = new Dictionary<string, string>(); long ruaMs = -10000; public volatile int RuasIguais = 0;
    byte[] TabelaR() { uint tb = ReadU32(RUA_TABELA); return tb == 0 ? null : ReadRaw(tb, 1500 * 0x18); }
    public void CuidaRua(long now)
    {
        if (!RuaOn || now - ruaMs < 1000) return; ruaMs = now; byte[] t = TabelaR(); if (t == null) return; HashSet<ulong> vivos = new HashSet<ulong>();
        for (int i = 0; i < 1500; i++)
        {
            long r = BitConverter.ToUInt32(t, i * 0x18); if (r == 0) continue; ulong ch = BitConverter.ToUInt64(t, i * 0x18 + 8); vivos.Add(ch); if (ruaPontos.ContainsKey(ch) || ruaOutros.Contains(ch)) continue;
            byte[] b = ReadRaw(r, 0x80); if (b == null || BitConverter.ToUInt32(b, 0) != 0xBFB3C4 || BitConverter.ToUInt64(b, 0x68) != ch) continue;
            int n = 0; while (n < 32 && b[0x30 + n] >= 32 && b[0x30 + n] < 127) n++; string nome = Encoding.ASCII.GetString(b, 0x30, n); int m = nome.IndexOf("_en_");
            long c = 0; if (nome.StartsWith("s_") && m >= 3) { c = BitConverter.ToUInt32(b, 0x60); for (int k = 0; k < 128 && c != 0; k++) { byte[] q = ReadRaw(c, 0x18); if (q == null) { c = 0; break; } if (BitConverter.ToUInt32(q, 4) == 0x31) break; c = BitConverter.ToUInt32(q, 0x14); } }
            if (c == 0) { if (nome.StartsWith("s_") && nome.IndexOf("_ht_") > 0) ruaHts[ch] = new PontoH { Hash = BitConverter.ToUInt32(b, 0x50), Nome = nome, X = BitConverter.ToSingle(b, 0x10), Y = BitConverter.ToSingle(b, 0x18) }; ruaOutros.Add(ch); continue; } uint tipo = ReadU32(c + 0x578); if (tipo > 8) continue;
            ruaPontos[ch] = new PontoR { Comp = c, Nome = nome.Substring(m + 4), Rua = nome.Substring(2, m - 2), Tipo = tipo, Cel = ReadU32(r + 0x80), Hash = BitConverter.ToUInt32(b, 0x50), Velho = ruaVelhos.Contains(ch) };
        }
        foreach (ulong k in new List<ulong>(ruaHts.Keys)) if (!vivos.Contains(k)) ruaHts.Remove(k);
        ruaOutros.IntersectWith(vivos); SortedDictionary<string, List<string>> por = new SortedDictionary<string, List<string>>(); HashSet<string> velhas = new HashSet<string>(); Dictionary<uint, bool> elfos = new Dictionary<uint, bool>(); Dictionary<uint, string> elfoNomes = new Dictionary<uint, string>();
        foreach (ulong ch in new List<ulong>(ruaPontos.Keys))
        {
            if (!vivos.Contains(ch)) { ruaPontos.Remove(ch); continue; } PontoR p = ruaPontos[ch]; if (p.Tipo == 0) continue; if (!por.ContainsKey(p.Rua)) por[p.Rua] = new List<string>(); if (p.Velho) velhas.Add(p.Rua);
            if (p.Tipo >= 5) { bool vivo; elfos.TryGetValue(p.Cel, out vivo); elfos[p.Cel] = vivo || (ReadU32(p.Comp + 0xA9C) != 0 && ReadU32(p.Comp + 0xA50) == 0); elfoNomes[p.Cel] = p.Rua; }
            if (ReadU32(p.Comp + (p.Tipo <= 4 ? 0xA98 : 0xA9C)) != 0) por[p.Rua].Add((p.Tipo <= 4 ? "" : "INIMIGO:") + p.Nome);
        }
        CuidaElfos(now, elfos, elfoNomes);
        foreach (string r in new List<string>(ruaVi.Keys)) if (!por.ContainsKey(r)) { ruaVi.Remove(r); ruaDisse.Remove(r); }
        foreach (KeyValuePair<string, List<string>> kv in por)
        {
            kv.Value.Sort(string.CompareOrdinal); string s = string.Join(" ", kv.Value.ToArray()), a; if (!ruaVi.TryGetValue(kv.Key, out a) || a != s) { ruaVi[kv.Key] = s; continue; }
            if (ruaDisse.TryGetValue(kv.Key, out a) && a == s) continue; ruaDisse[kv.Key] = s; bool ve = velhas.Contains(kv.Key); if (!ve) RuasIguais++;
            AnotaN(now, "rua " + kv.Key + (ve ? " (sorteada antes do coop): " : " (sorteio igual): ") + s);
        }
    }
    // ===== GARAGENS (v1.6.17) =====
    // Componente 27, estado em +0x18: 0 fechada, 1 aberta, 2 fechando,
    // 3 abrindo, 4 trancada; +0x10 = 4 quando esta na sala atual.
    // A troca usa a funcao do jogo (0x8CF870), testada no abre-porta.
    // Pacote SPG1: +nome = aberta aqui, -nome = acabei de fechar.
    // Aberta vence; so fecha no outro quem foi fechada de verdade.
    const uint VT_PORTA = 0xBF4204;
    static readonly byte[] MUDA_P = { 0x55, 0x8B, 0xEC, 0x83, 0x79, 0x18, 0x04, 0x8B, 0x55, 0x14, 0x8B, 0x45 };
    public volatile bool PortaOn = false;
    public volatile int PortaVistas = 0, PortaFeitas = 0, PortaFalhas = 0;
    class Gar { public string Nome; public long No, Desde, Espera; public bool Aberta, Avisou; public int Tent; }
    List<Gar> gars = new List<Gar>(), caixas = new List<Gar>();
    Dictionary<string, long> fechei = new Dictionary<string, long>();
    uint kidId = 0, kidSer = 0;
    HashSet<string> garRec = new HashSet<string>(); int garArea = 0; long garMs = -10000, garEnvio = -10000; string garUltimo = "";
    int EstadoGar(long no)
    {
        byte[] b = ReadRaw(no, 0x1C);
        if (b == null || BitConverter.ToUInt32(b, 0) != VT_PORTA || BitConverter.ToInt32(b, 0x10) != 4) return -1;
        int e = BitConverter.ToInt32(b, 0x18); return e >= 0 && e <= 4 ? e : -1;
    }
    bool RecebeGar(byte[] b)
    {
        if (b.Length < 8 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x47 || b[3] != 0x31) return false;
        string[] n = System.Text.Encoding.ASCII.GetString(b, 8, b.Length - 8).Split(new char[] { (char)10 }, StringSplitOptions.RemoveEmptyEntries);
        lock (pedidosLock) { garRec = new HashSet<string>(n); garArea = BitConverter.ToInt32(b, 4); garMs = clock.ElapsedMilliseconds; }
        return true;
    }
    int PedeGar(Gar o, bool abrir)
    {
        if (ReadU32(hdrQ + 12) < 60 || ReadU32(hdrQ + 8) != 1 || kidId == 0) return 0;
        uint antes = ReadU32(hdrQ + 12); for (int i = 0; i < 5 && ReadU32(hdrQ + 12) == antes; i++) Thread.Sleep(100);
        if (ReadU32(hdrQ + 12) == antes || !PodeEscrever()) return 5;
        int e = EstadoGar(o.No);
        if (abrir ? (e != 0 && e != 4) : e != 1) return 4;
        WriteU32(hdrQ + 16, (uint)o.No);
        WriteU32(hdrQ + 20, kidId); WriteU32(hdrQ + 24, kidSer);
        WriteU32(hdrQ + 0x24, abrir ? 3u : 2u);
        WriteU32(hdrQ, 5);
        for (int i = 0; i < 100 && running; i++) { Thread.Sleep(10); uint c = ReadU32(hdrQ); if (c == 3 || c == 4) return (int)c; }
        if (ReadU32(hdrQ) == 5) WriteU32(hdrQ, 0);
        return 5;
    }
    void CuidaGaragens(int area, long now)
    {
        HashSet<string> rec;
        lock (pedidosLock) { rec = garArea == area && now - garMs < 3000 ? garRec : null; }
        foreach (Gar o in caixas)
        {
            int e = EstadoGar(o.No); if (e < 0 || e == o.Tent) continue;
            if (o.Tent != -9 || e == 1) Anota(now, "bau (so anota): " + o.Nome + " " + o.Tent + ">" + e);
            o.Tent = e;
        }
        List<string> diz = new List<string>();
        foreach (Gar o in gars)
        {
            int e = EstadoGar(o.No);
            if (e < 0) { o.Aberta = false; o.Desde = now; continue; }
            if (e == 1 || e == 3)
            {
                if (!o.Aberta) { o.Aberta = true; PortaVistas++; Anota(now, "garagem abriu aqui: " + o.Nome); }
                fechei.Remove(o.Nome);
                diz.Add("+" + o.Nome);
            }
            else if (o.Aberta)
            {
                o.Aberta = false;
                if (e != 4) { fechei[o.Nome] = now; PortaVistas++; Anota(now, "garagem fechou aqui: " + o.Nome); }
            }
            // Avisa ate o parceiro fechar a dele (2 s no minimo).
            long f;
            if (fechei.TryGetValue(o.Nome, out f))
            {
                if (now - f >= 2000 && rec != null && !rec.Contains("+" + o.Nome)) fechei.Remove(o.Nome);
                else diz.Add("-" + o.Nome);
            }
        }
        string agora = area + ":" + string.Join("|", diz.ToArray());
        if (agora != garUltimo || now - garEnvio >= 1000)
        {
            byte[] p = PacoteQuebra(area, diz); p[2] = 0x47;
            udpSend.Send(p, p.Length); garUltimo = agora; garEnvio = now;
        }
        if (rec == null || !QuebraOn || !PortaOn) return;
        foreach (Gar o in gars)
        {
            int e = EstadoGar(o.No);
            bool abrir = (e == 0 || e == 4) && rec.Contains("+" + o.Nome) && !fechei.ContainsKey(o.Nome);
            bool fechar = e == 1 && rec.Contains("-" + o.Nome);
            if (!abrir && !fechar) { if (e == 1 || e == 0) o.Tent = 0; continue; }
            if (now - o.Desde < 1500 || now < o.Espera) continue;
            int c = PedeGar(o, abrir);
            if (c == 0) return;
            if (c == 5)
            {
                if (!o.Avisou) Anota(now, "jogo parado, garagem espera: " + o.Nome);
                o.Avisou = true; return;
            }
            o.Avisou = false; e = EstadoGar(o.No);
            bool ok = abrir ? (e == 3 || e == 1) : (e == 2 || e == 0);
            if (ok) { o.Aberta = abrir; o.Tent = 0; PortaFeitas++; }
            else { PortaFalhas++; o.Tent++; }
            // 1,5 s pra porta terminar de mexer; 3 falhas = 10 s.
            o.Espera = now + (o.Tent >= 3 ? 10000 : 1500);
            Anota(now, "garagem do parceiro: " + (abrir ? "abrir " : "fechar ") + o.Nome + " resposta=" + c + " estado=" + e);
            return;
        }
    }

    // ===== HOST DA HISTORIA (v1.6.25) =====
    // O convidado copia do host, pela funcao do jogo (testada no
    // avanca-missao). So nas missoes liberadas e so pra frente.
    // v1.6.26: fecha a missao tambem, por ultimo e so com os objetivos
    // iguais. A funcao do jogo da a experiencia e o premio ao fechar.
    static readonly byte[] MUDA_M = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x24 };
    // v1.6.59: todas, menos o comeco do jogo, a nave e os gnomos (fases em que
    // cada um esta preso na sua). Dormir (SONO) cada PC faz o seu: so liga.
    static readonly string[] FORA_M = { "102_mq001", "102_mq01_", "113_", "102_mq26_" }, SONO = { "102_mq09_", "102_mq25_", "102_mq35_" };
    static bool Comeca(string n, string[] l) { foreach (string p in l) if (n.StartsWith(p)) return true; return false; }
    static string DaMissao(string n) { int i = n.IndexOf((char)95); i = i < 0 ? -1 : n.IndexOf((char)95, i + 1); return i < 0 ? n : n.Substring(0, i); }
    // Item da historia (chave, item de missao, golpe de mapa, grupo): mesma lista
    // dos amigos, valor 34 no pacote. O convidado ganha uma vez por sessao.
    const int ITEM = 34; HashSet<uint> itensM = new HashSet<uint>(), itensDei = new HashSet<uint>(); public volatile int ItensFeitos = 0;
    Dictionary<uint, int> totalM = new Dictionary<uint, int>(); volatile bool outroDia = false;
    // v1.6.58: "volte ao Cartman". O convidado so liga; quem termina e a cena
    // do Cartman no jogo dele, que tambem ensina o golpe.
    const string VOLTA = "102_mq03_31_";
    public volatile bool MissaoOn = false, SouHost = false, OutroHost = false;
    public volatile int MissaoFeitas = 0, MissaoFalhas = 0;
    // v1.6.27: amigos do perfil (tipo 2, valor 33). Ficam no mesmo
    // componente (+0x28/+0x2C). O convidado so ganha os que o host tem.
    static readonly byte[] DA_AMIGO = { 0x55, 0x8B, 0xEC, 0x81, 0xEC, 0x18, 0x01, 0x00, 0x00 };
    const int AMIGO = 33;
    public volatile bool AmigoOn = false;
    public volatile int AmigosFeitos = 0, AmigosAqui = 0, AmigosLa = 0;
    HashSet<uint> amigosM = new HashSet<uint>();
    class PassoM { public uint Cod; public int Tipo, Est; public bool Item; public int Alvo { get { return Item ? ITEM : Tipo * 16 + Est; } } }
    volatile PassoM passoM = null;
    long missaoComp = 0;
    Dictionary<uint, int> tentM = new Dictionary<uint, int>();
    // Primeiro abre a missao, depois o que foi feito, o ativo, e fecha.
    PassoM ProximoPasso(Dictionary<uint, int> eu, Dictionary<uint, int> ele)
    {
        List<uint> cods = new List<uint>();
        foreach (uint c in DifereM(eu, ele))
        {
            string n = NomeM(c);
            if (nomesM.ContainsKey(c) && EstDe(eu, c) < 32 && EstDe(ele, c) < 32 && !Comeca(n, FORA_M)) cods.Add(c);
        }
        cods.Sort(delegate(uint a, uint b) { return string.CompareOrdinal(NomeM(a), NomeM(b)); });
        bool treinando = EstDe(ele, Cod("102_mq03_33_train")) != 16; HashSet<string> preso = new HashSet<string>(); PassoM melhor = null; int nota = 9;
        foreach (uint c in cods)
        {
            int alvo = EstDe(ele, c), meu = EstDe(eu, c), n = 9; string nm = NomeM(c); int tt; totalM.TryGetValue(c, out tt); if (tt >= 8) continue;
                if (alvo == 16 && ((treinando && nm.StartsWith(VOLTA)) || Comeca(nm, SONO))) alvo = 18; if (alvo == 3 && Comeca(nm, SONO)) alvo = 2; if (alvo == meu) continue; tentM.TryGetValue(c, out n);
            int o = (alvo == 2 || alvo == 3) && (meu == -1 || meu == 1) ? 0 : alvo == 3 && meu == 2 ? 3 : alvo == 16 && (meu == -1 || meu == 18) ? 1 : alvo == 18 && meu == -1 ? 2 : alvo == 1 && meu == -1 ? 4 : 9;
            if (n >= 3 && o < 3) preso.Add(DaMissao(nm)); if (o == 3 && preso.Contains(DaMissao(nm))) continue;
            if (n >= 3 || o >= nota) continue;
            nota = o; melhor = new PassoM { Cod = c, Tipo = alvo < 16 ? 0 : 1, Est = o == 0 ? 2 : alvo & 15 };
        }
        if (melhor != null && nota == 3 && preso.Contains(DaMissao(NomeM(melhor.Cod)))) melhor = null;
        if (melhor == null && AmigoOn) foreach (KeyValuePair<uint, int> k in ele)
        {
            int n; tentM.TryGetValue(k.Key, out n);
            if (k.Value == AMIGO && n < 3 && amigosM.Contains(k.Key) && !eu.ContainsKey(k.Key)) return new PassoM { Cod = k.Key, Tipo = 2, Est = 1 };
        }
        if (melhor == null && AmigoOn) foreach (KeyValuePair<uint, int> k in ele)
        {
            int n; tentM.TryGetValue(k.Key, out n);
            if (k.Value == ITEM && n < 3 && itensM.Contains(k.Key) && !itensDei.Contains(k.Key) && !eu.ContainsKey(k.Key)) return new PassoM { Cod = k.Key, Tipo = 2, Est = 1, Item = true };
        }
        return melhor;
    }
    // Kid andando ou parado no mundo: fora de conversa, cena e carga.
    bool KidLivre() { long n = node12Kid; if (n == 0) return false; uint e = ReadU32(n + 0x18); return e >= 76 && e <= 126; }
    int PedeMissao(PassoM p)
    {
        if (!QuebraOn || !MissaoOn || ReadU32(hdrQ + 12) < 60 || ReadU32(hdrQ + 8) != 1) return 0;
        uint antes = ReadU32(hdrQ + 12); for (int i = 0; i < 5 && ReadU32(hdrQ + 12) == antes; i++) Thread.Sleep(100);
        if (ReadU32(hdrQ + 12) == antes || !PodeEscrever() || !KidLivre()) return 5;
        Dictionary<uint, int> eu = LeMissoes(); if (eu == null || missaoComp == 0) return 5;
        if (EstDe(eu, p.Cod) == p.Alvo) return 3;
        WriteU32(hdrQ + 16, (uint)missaoComp); WriteU32(hdrQ + 20, p.Cod); WriteU32(hdrQ + 24, (uint)p.Est); WriteU32(hdrQ + 0x28, (uint)p.Tipo);
        WriteU32(hdrQ, 6);
        for (int i = 0; i < 100 && running; i++) { Thread.Sleep(10); uint c = ReadU32(hdrQ); if (c == 3 || c == 4) return (int)c; }
        if (ReadU32(hdrQ) == 6) WriteU32(hdrQ, 0);
        return 5;
    }
    // ===== VARIAVEIS DA HISTORIA (v1.6.57) =====
    // A missao do Tweek tambem muda variaveis do jogo (porta do Kenny, saida
    // pelo telhado, Tweek no reino). Tabela VARS, 0x38 cada: codigo +4, em uso
    // +8, valor +0x30. A funcao do jogo (0x796D50) tambem so grava o +0x30.
    // Pacote SPV1: +4 e host, depois 8 bytes por item (codigo, valor).
    // Copia cada valor do host uma vez, e so com os objetivos do Tweek iguais.
    static readonly string[] VARS_M = { "10251_b_need_coffee", "10222_b_sq07_active", "10222_b_door_locked", "10255_b_meth_defeated", "10255_b_roof_open", "102_b_spawn_tweek_front", "10202_b_spawn_tweek", "10267_b_guard_defeated", "10202_b_spawn_token" };
    // Abrem a cena do Cartman no quintal. Nao se copia o valor do host (2 = ja
    // viu, e o convidado perderia a cena): liga 1 se aqui esta 0, com o
    // "volte ao Cartman" ativo aqui e ja liberado no host.
    static readonly string[] VARS_U = { "10202_n_rescue_craig", "10202_b_dragonshout_ready" };
    static readonly string[] MISSOES_V = { "102_sq07_", "102_mq03_10_", "102_mq03_15_", "102_mq03_20_", "102_mq03_25_", "102_mq10_" };
    public volatile int VarsFeitas = 0, VarsFalhas = 0;
    class AvisoV { public bool Host; public Dictionary<uint, float> D; public long Ms, Desde; }
    volatile AvisoV varsDele = null; volatile bool varsDeNovo = false; long varsMs = -10000;
    Dictionary<uint, float> varsCopiei = new Dictionary<uint, float>();
    // v1.6.59: o que o mundo guarda (porta aberta, inimigo vencido, quem aparece).
    // So sobe: copia se la nao e 0 e aqui e 0. Fora: falas, tutoriais, cenas e as
    // fases com quebra-cabeca proprio (cerco da escola, casa, nave, fortaleza).
    static readonly System.Text.RegularExpressions.Regex V_SIM = new System.Text.RegularExpressions.Regex("_(defeated|destroyed|rescued|freed|complete|completed|saved|captured|unlocked|unblocked|broken|blown|shot|smashed|open|opened)$|_friended_|_helped_|_recruited_|_met_|_spawn_(tweek|token|craig|clyde|jimmy|kyle|stan|kenny|scott|butters|monica|dougie)$|_on_[a-z]+_quest$|_jimbo_quest$|_cartman_at_training$");
    static readonly System.Text.RegularExpressions.Regex V_NAO = new System.Text.RegularExpressions.Regex("^0_|^demo|^10730|^112_|^1120|^113|^137|:|_bsr?_|_cvr?_|tut|scene|test|companion|music|bark|intro|tent|door_open$");
    static bool DoMundo(string s) { return V_SIM.IsMatch(s) && !V_NAO.IsMatch(s) && Array.IndexOf(VARS_M, s) < 0 && Array.IndexOf(VARS_U, s) < 0; }
    const string LIVRO = "0_n_active_book"; Dictionary<uint, string> nomesV = new Dictionary<uint, string>(); bool avisouDia = false;
    // Dia diferente da historia: nao copia nada ate o convidado chegar la.
    bool OutroDia(long now)
    {
        AvisoV a = varsDele; float la, ca; uint c = Cod(LIVRO); Dictionary<uint, float> t = todasV; if (a == null || t == null || !a.D.TryGetValue(c, out la) || !t.TryGetValue(c, out ca)) { outroDia = false; return false; }
        outroDia = la != ca; if (outroDia && !avisouDia) { avisouDia = true; AnotaM(now, "dia diferente: aqui=" + ca + " host=" + la); lock (Avisos) Avisos.Enqueue("O host esta em outro dia da historia. Avance no seu jogo ate o mesmo dia."); }
        if (!outroDia) avisouDia = false; return outroDia;
    }
    static string NomeV(uint c) { foreach (string s in VARS_M) if (Cod(s) == c) return s; foreach (string s in VARS_U) if (Cod(s) == c) return s; return c.ToString("X8"); }
    Dictionary<uint, long> OndeVars()
    {
        Dictionary<uint, long> d = new Dictionary<uint, long>(); long t = ReadU32(VARS); uint q = ReadU32(VARS + 4); if (t == 0 || q == 0 || q > 20000) return d;
        byte[] b = ReadRaw(t, (int)q * 0x38); if (b == null) return d; HashSet<uint> quer = new HashSet<uint>(); foreach (string s in VARS_M) quer.Add(Cod(s)); foreach (string s in VARS_U) quer.Add(Cod(s));
        for (int i = 0; i < q; i++) { uint c = BitConverter.ToUInt32(b, i * 0x38 + 4); if (BitConverter.ToUInt32(b, i * 0x38 + 8) == 0) continue; if (quer.Contains(c)) { d[c] = t + i * 0x38; continue; }
            string nv; lock (nomesV) if (!nomesV.TryGetValue(c, out nv)) { int f = 0; while (f < 32 && b[i * 0x38 + 0x10 + f] > 32 && b[i * 0x38 + 0x10 + f] < 127) f++; nv = System.Text.Encoding.ASCII.GetString(b, i * 0x38 + 0x10, f); if (nv != LIVRO && !DoMundo(nv)) nv = ""; nomesV[c] = nv; }
            if (nv != "") d[c] = t + i * 0x38; }
        return d;
    }
    Dictionary<uint, float> LeVars(Dictionary<uint, long> onde)
    {
        Dictionary<uint, float> d = new Dictionary<uint, float>();
        foreach (KeyValuePair<uint, long> k in onde) { byte[] b = ReadRaw(k.Value, 0x38); if (b == null || BitConverter.ToUInt32(b, 4) != k.Key || BitConverter.ToUInt32(b, 8) == 0) return null; d[k.Key] = BitConverter.ToSingle(b, 0x30); }
        return d;
    }
    public static byte[] PacoteVars(bool host, Dictionary<uint, float> d)
    {
        List<byte> l = new List<byte>(new byte[] { 0x53, 0x50, 0x56, 0x31, (byte)(host ? 1 : 0), 0, 0, 0 });
        foreach (KeyValuePair<uint, float> k in d) { l.AddRange(BitConverter.GetBytes(k.Key)); l.AddRange(BitConverter.GetBytes(k.Value)); }
        return l.ToArray();
    }
    bool RecebeVars(byte[] b)
    {
        if (b.Length < 8 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x56 || b[3] != 0x31) return false;
        Dictionary<uint, float> d = new Dictionary<uint, float>(); for (int i = 8; i + 8 <= b.Length; i += 8) d[BitConverter.ToUInt32(b, i)] = BitConverter.ToSingle(b, i + 4);
        long now = clock.ElapsedMilliseconds; AvisoV a = varsDele; if (a != null && now - a.Ms > 3000) a = null; float v;
        // b[5] = 1: outro pedaco do mesmo aviso, soma com o que ja chegou.
        if (a != null) foreach (KeyValuePair<uint, float> k in a.D) if (!d.ContainsKey(k.Key) && (b[5] == 1 || Array.IndexOf(VARS_M, NomeV(k.Key)) < 0)) d[k.Key] = k.Value;
        bool igual = a != null && a.D.Count == d.Count;
        if (igual) foreach (KeyValuePair<uint, float> k in d) if (!a.D.TryGetValue(k.Key, out v) || v != k.Value) igual = false;
        varsDele = new AvisoV { Host = b[4] == 1, D = d, Ms = now, Desde = igual ? a.Desde : now }; return true;
    }
    // "pronta" no host nao trava: ela so vira ABERTA quando ele aceita.
    bool TweekIgual(Dictionary<uint, int> eu, Dictionary<uint, int> ele)
    {
        foreach (uint c in DifereM(eu, ele)) { string n = NomeM(c); foreach (string p in MISSOES_V) if (n.StartsWith(p) && !(EstDe(ele, c) == 1 && EstDe(eu, c) == -1)) return false; }
        return true;
    }
    void CuidaVars(long now)
    {
        AvisoV a = varsDele; if (SouHost || !OutroHost || !MissaoOn || a == null || !a.Host || now - a.Ms > 3000 || now - a.Desde < 1500 || now - varsMs < 500) return; varsMs = now;
        if (varsDeNovo) { varsDeNovo = false; foreach (string s in VARS_M) varsCopiei.Remove(Cod(s)); }
        List<uint> falta = new List<uint>(); float v; uint livro = Cod(LIVRO); if (outroDia) return; foreach (KeyValuePair<uint, float> k in a.D) if (k.Key != livro && Array.IndexOf(VARS_U, NomeV(k.Key)) < 0) if (!varsCopiei.TryGetValue(k.Key, out v) || v != k.Value) falta.Add(k.Key);
        if (passoM != null || !PodeEscrever() || !KidLivre()) return;
        Dictionary<uint, int> eu = LeMissoes(), ele; lock (missaoLock) { ele = now - missaoMs < 3000 ? missaoRec : null; }
        if (eu == null || ele == null || !TweekIgual(eu, ele)) return; PassoM falta1 = ProximoPasso(eu, ele); bool semPasso = falta1 == null || falta1.Tipo == 2;
        uint cv = Cod("102_mq03_31_return"); bool volta = EstDe(eu, cv) == 18 && (EstDe(ele, cv) == 18 || EstDe(ele, cv) == 16); bool treinou = EstDe(ele, Cod("102_mq03_33_train")) == 16 && EstDe(eu, Cod("102_mq03_33_train")) == 16; if (falta.Count == 0 && !volta && !treinou) return;
        Dictionary<uint, long> onde = OndeVars(); Dictionary<uint, float> aqui = LeVars(onde); if (aqui == null || aqui.Count == 0) return;
        if (volta) foreach (string s in VARS_U)
        {
            uint c = Cod(s); if (!aqui.TryGetValue(c, out v) || v != 0) continue;
            WriteF(onde[c] + 0x30, 1); if (ReadF(onde[c] + 0x30) != 1) { VarsFalhas++; return; }
            VarsFeitas++; AnotaM(now, "liberei a cena do Cartman aqui: " + s + " 0 -> 1");
        }
        // Host ja treinou: a porta do quintal volta ao normal aqui tambem.
        if (treinou) { uint c = Cod("10202_b_dragonshout_ready"); if (aqui.TryGetValue(c, out v) && v != 0) { WriteF(onde[c] + 0x30, 0); VarsFeitas++; AnotaM(now, "treino acabou no host: quintal normal aqui"); } }
        foreach (uint c in falta)
        {
            float q = a.D[c]; string nv; bool mundo; lock (nomesV) mundo = nomesV.TryGetValue(c, out nv) && nv != "";
            if (Array.IndexOf(VARS_M, NomeV(c)) < 0)
            {
                if (!mundo || !aqui.TryGetValue(c, out v) || v != 0 || q == 0) { if (semPasso) varsCopiei[c] = q; continue; } if (!semPasso) continue;
                WriteF(onde[c] + 0x30, q); if (ReadF(onde[c] + 0x30) != q) { VarsFalhas++; return; } varsCopiei[c] = q; VarsFeitas++; AnotaM(now, "mundo igual ao host: " + nv + " 0 -> " + q); continue;
            } if (!aqui.TryGetValue(c, out v)) { varsCopiei[c] = q; if (Array.IndexOf(VARS_M, NomeV(c)) >= 0) { VarsFalhas++; AnotaM(now, "variavel nao achada aqui: " + NomeV(c)); } continue; }
            if (v == q) { varsCopiei[c] = q; continue; }
            WriteF(onde[c] + 0x30, q); bool ok = ReadF(onde[c] + 0x30) == q; if (!ok) { VarsFalhas++; return; }
            varsCopiei[c] = q; VarsFeitas++; AnotaM(now, "variavel igual ao host: " + NomeV(c) + " " + v + " -> " + q);
        }
    }
    void CuidaMissao(long now)
    {
        PassoM p = passoM; if (p == null) return;
        int c = PedeMissao(p);
        if (c == 0 || c == 5) { passoM = null; return; }
        Dictionary<uint, int> eu = LeMissoes(); bool ok = eu != null && EstDe(eu, p.Cod) == p.Alvo; int tt; totalM.TryGetValue(p.Cod, out tt); totalM[p.Cod] = tt + 1; if (ok && p.Item) lock (missaoLock) { itensDei.Add(p.Cod); ItensFeitos++; }
        string x = NomeM(p.Cod) + " = " + EstM(p.Tipo * 16 + p.Est);
        int n; tentM.TryGetValue(p.Cod, out n); tentM[p.Cod] = ok ? 0 : n + 1;
        if (!ok) MissaoFalhas++; else if (p.Item) { } else if (p.Tipo == 2) AmigosFeitos++; else { MissaoFeitas++; varsDeNovo = true; }
        AnotaM(now, "igual ao host: " + x + " resposta=" + c + " ok=" + ok);
        if (ok) lock (Avisos) Avisos.Enqueue(p.Item ? "Item da historia, igual ao host: " + NomeM(p.Cod) : p.Tipo == 2 ? "Amigo novo, igual ao host: " + NomeM(p.Cod) : "Avancei igual ao host: " + x);
        passoM = null;
    }

    // ===== AVISO DE MISSAO (v1.6.24) - SO LEITURA =====
    // Componente 39 do Kid (0xBFAB64): +0x18/+0x1C missoes, +0x20/+0x24
    // objetivos (16 bytes: codigo, estado, final). Pacote SPM1: 5 bytes
    // por item (codigo, tipo*16+estado), so o que saiu do estado inicial.
    // v1.6.25: byte 4 do pacote = 1 se quem manda e o host.
    const uint VT_MISSAO = 0xBFAB64;
    static readonly string[] EM = { "escondida", "pronta", "ABERTA", "FECHADA", "falhou" };
    static readonly string[] EO = { "FEITO", "falhou", "ATIVO", "inativo" };
    public List<string> Missoes = new List<string>();
    public Queue<string> Avisos = new Queue<string>();
    public volatile string MissaoInfo = "esperando";
    public volatile int MissaoDif = 0;
    Dictionary<uint, string> nomesM = new Dictionary<uint, string>();
    readonly object missaoLock = new object();
    Dictionary<uint, int> missaoRec = null; long missaoMs = -10000;
    Thread tMissao;
    void NomesMissao()
    {
        foreach (long tb in new long[] { 0x2002A18, 0x20017E8 })
        {
            uint n = ReadU32(tb + 0x64), p = ReadU32(tb + 0x68);
            if (n == 0 || n > 5000 || p == 0) continue;
            for (int i = 0; i < n; i++)
            {
                long o = ReadU32(p + 4L * i); if (o == 0) continue;
                byte[] b = ReadRaw(o, 0x30); if (b == null) continue;
                int f = 0x10; while (f < 0x30 && b[f] > 32 && b[f] < 127) f++;
                if (f > 0x10) nomesM[BitConverter.ToUInt32(b, 4)] = System.Text.Encoding.ASCII.GetString(b, 0x10, f - 0x10);
            }
        }
    }
    // 10 golpe de mapa, 19 e 20 chaves, 21 item de missao, 22 grupos.
    static bool DaHistoria(uint t) { return t == 10 || (t >= 19 && t <= 22); }
    // Amigo = desbloqueavel do tipo 8 na tabela 0x2002100.
    void NomesAmigo()
    {
        uint n = ReadU32(0x2002164), p = ReadU32(0x2002168);
        if (n == 0 || n > 5000 || p == 0) return;
        for (int i = 0; i < n; i++)
        {
            byte[] b = ReadRaw(ReadU32(p + 4L * i), 0x24); if (b == null || (BitConverter.ToUInt32(b, 0xC) != 8 && !DaHistoria(BitConverter.ToUInt32(b, 0xC)))) continue;
            uint c = BitConverter.ToUInt32(b, 0); bool amigo = BitConverter.ToUInt32(b, 0xC) == 8; if (amigo) amigosM.Add(c); else itensM.Add(c);
            byte[] s = ReadRaw(BitConverter.ToUInt32(b, 0x20), 40); if (s == null) continue;
            int f = 0; while (f < 40 && s[f] > 32 && s[f] < 127) f++;
            nomesM[c] = (amigo ? "amigo " : "item " + c.ToString("X8") + " ") + System.Text.Encoding.ASCII.GetString(s, 0, f).Replace("ic_por_", "");
        }
    }
    string NomeM(uint c) { string s; return nomesM.TryGetValue(c, out s) ? s : c.ToString("X8"); }
    static string EstM(int v)
    {
        if (v < 0) return "inicial";
        if (v >= 32) return "SIM";
        string[] e = v < 16 ? EM : EO; int k = v & 15; return k < e.Length ? e[k] : k.ToString();
    }
    // null = Kid fora do mundo ou lista ainda carregando.
    public Dictionary<uint, int> LeMissoes()
    {
        long rec = recKid; byte[] r = ReadRaw(rec, 0x64);
        if (r == null || System.Text.Encoding.ASCII.GetString(r, 0x30, 9) != "_player_1") return null;
        long no = BitConverter.ToUInt32(r, 0x60);
        for (int q = 0; q < 128 && no != 0; q++)
        {
            byte[] c = ReadRaw(no, 0x30); if (c == null) return null;
            if (BitConverter.ToUInt32(c, 4) != 39 || BitConverter.ToUInt32(c, 0) != VT_MISSAO) { no = BitConverter.ToUInt32(c, 0x14); continue; }
            Dictionary<uint, int> d = new Dictionary<uint, int>();
            for (int tipo = 0; tipo < 2; tipo++)
            {
                uint p = BitConverter.ToUInt32(c, 0x18 + 8 * tipo), n = BitConverter.ToUInt32(c, 0x1C + 8 * tipo);
                if (p == 0 || n == 0 || n > 1000) return null;
                byte[] b = ReadRaw(p, (int)n * 16); if (b == null) return null;
                for (int i = 0; i < n; i++)
                {
                    int e = BitConverter.ToInt32(b, i * 16 + 4); if (e < 0 || e > 15) return null;
                    if (e != (tipo == 0 ? 0 : 3)) d[BitConverter.ToUInt32(b, i * 16)] = tipo * 16 + e;
                }
            }
            uint pa = BitConverter.ToUInt32(c, 0x28), na = BitConverter.ToUInt32(c, 0x2C);
            if (amigosM.Count > 0 && pa != 0 && na > 0 && na <= 5000)
            {
                byte[] b = ReadRaw(pa, (int)na * 16); if (b == null) return null;
                for (int i = 0; i < na; i++) { uint k = BitConverter.ToUInt32(b, i * 16); if (BitConverter.ToInt32(b, i * 16 + 4) > 0) { if (amigosM.Contains(k)) d[k] = AMIGO; else if (itensM.Contains(k)) d[k] = ITEM; } }
            }
            byte[] c2 = ReadRaw(no, 0x30); if (!Same(c, c2)) return null;
            missaoComp = no; return d;
        }
        return null;
    }
    public static byte[] PacoteMissao(Dictionary<uint, int> d)
    {
        List<byte> l = new List<byte>(new byte[] { 0x53, 0x50, 0x4D, 0x31, 0, 0, 0, 0 });
        foreach (KeyValuePair<uint, int> k in d) { l.AddRange(BitConverter.GetBytes(k.Key)); l.Add((byte)k.Value); }
        if (l.Count == 20 || l.Count == 28) l.Add(0);
        return l.ToArray();
    }
    bool RecebeMissao(byte[] b)
    {
        if (b.Length < 8 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x4D || b[3] != 0x31) return false;
        Dictionary<uint, int> d = new Dictionary<uint, int>();
        for (int i = 8; i + 5 <= b.Length; i += 5) d[BitConverter.ToUInt32(b, i)] = b[i + 4];
        OutroHost = b[4] == 1;
        lock (missaoLock) { missaoRec = d; missaoMs = clock.ElapsedMilliseconds; }
        return true;
    }
    static List<uint> DifereM(Dictionary<uint, int> a, Dictionary<uint, int> b)
    {
        List<uint> l = new List<uint>(); int v;
        foreach (KeyValuePair<uint, int> k in a) if (!b.TryGetValue(k.Key, out v) || v != k.Value) l.Add(k.Key);
        foreach (KeyValuePair<uint, int> k in b) if (!a.ContainsKey(k.Key)) l.Add(k.Key);
        return l;
    }
    static int Amigos(Dictionary<uint, int> d) { int n = 0; foreach (int v in d.Values) if (v == AMIGO) n++; return n; }
    static int EstDe(Dictionary<uint, int> d, uint c) { int v; return d.TryGetValue(c, out v) ? v : -1; }
    void AnotaM(long now, string s) { if (Missoes.Count < 3000) Missoes.Add("t=" + now + " " + s); }
    // v1.6.49: amigo que so o convidado tem = save dele mais adiantado. O mod
    // copia do host pra ca, mas nao tira: so avisa, uma vez, apos 15 s igual.
    string sobraM = "", sobraDita = ""; long sobraMs = 0;
    public static string AmigosSobrando(Dictionary<uint, int> eu, Dictionary<uint, int> ele, Dictionary<uint, string> nomes)
    {
        List<string> l = new List<string>(); string n;
        foreach (KeyValuePair<uint, int> k in eu) if (k.Value == AMIGO && EstDe(ele, k.Key) != AMIGO) l.Add(nomes.TryGetValue(k.Key, out n) ? n.Replace("amigo ", "") : k.Key.ToString("X8"));
        l.Sort(); return string.Join(", ", l.ToArray());
    }
    void SaveAdiante(long now, Dictionary<uint, int> eu, Dictionary<uint, int> ele)
    {
        string s = SouHost || !OutroHost || batDentro ? "" : AmigosSobrando(eu, ele, nomesM);
        if (s != sobraM) { sobraM = s; sobraMs = now; }
        if (s == "" || s == sobraDita || now - sobraMs < 15000) return;
        sobraDita = s; AnotaM(now, "save deste PC mais adiantado que o do host, amigos a mais: " + s);
        lock (Avisos) Avisos.Enqueue("SAVE DIFERENTE: este PC ja tem " + s + " como amigo e o host nao. Carregue o mesmo save do host.");
    }
    // Detector da historia (v1.6.58), so leitura: toda variavel que muda aqui.
    // A que muda sem parar para na 12a vez.
    public List<string> Variaveis = new List<string>(); Dictionary<uint, float> todasV = null; Dictionary<uint, int> vezesV = new Dictionary<uint, int>(); int areaV = 0;
    void DetectaVars(long now)
    {
        if (Variaveis.Count > 4000) return; int ar = MyAreaCode; if (ar > 0 && ar != areaV) { areaV = ar; Variaveis.Add("t=" + now + " area " + ar); }
        long t = ReadU32(VARS); uint q = ReadU32(VARS + 4); if (t == 0 || q == 0 || q > 20000) return; byte[] b = ReadRaw(t, (int)q * 0x38); if (b == null) return;
        Dictionary<uint, float> d = new Dictionary<uint, float>(); List<string> l = new List<string>();
        for (int i = 0; i < q; i++)
        {
            int o = i * 0x38; if (BitConverter.ToUInt32(b, o + 8) == 0) continue; uint c = BitConverter.ToUInt32(b, o + 4); float x = BitConverter.ToSingle(b, o + 0x30), v = 0; d[c] = x;
            if (todasV == null || ((todasV.TryGetValue(c, out v) || true) && v == x)) continue;
            int n; vezesV.TryGetValue(c, out n); vezesV[c] = ++n; if (n > 12) continue; int f = 0; while (f < 32 && b[o + 0x10 + f] > 32 && b[o + 0x10 + f] < 127) f++;
            l.Add("t=" + now + " " + System.Text.Encoding.ASCII.GetString(b, o + 0x10, f) + " " + v + " -> " + x + (n == 12 ? " (muda muito, parei)" : ""));
        }
        todasV = d; if (l.Count > 60) { Variaveis.Add("t=" + now + " " + l.Count + " de uma vez (carregou um save?)"); vezesV.Clear(); } else Variaveis.AddRange(l);
    }
    void MissaoLoop()
    {
        long ondeMs = 0; Dictionary<uint, long> ondeV = null; Dictionary<uint, float> varsAntes = null; Dictionary<uint, int> antes = null, eleAntes = null; string dito = "", cand = ""; long candMs = 0, euMs = -1, eleMs = 0;
        try { NomesMissao(); NomesAmigo(); } catch { }
        while (running)
        {
            try
            {
                Thread.Sleep(500);
                long now = clock.ElapsedMilliseconds;
                Dictionary<uint, int> eu = ChainValid ? LeMissoes() : null;
                if (eu == null) { MissaoInfo = "esperando"; euMs = -1; passoM = null; continue; }
                if (euMs < 0) euMs = now;
                if (antes == null) foreach (KeyValuePair<uint, int> k in eu) AnotaM(now, "inicio: " + NomeM(k.Key) + "=" + EstM(k.Value));
                else foreach (uint c in DifereM(antes, eu)) AnotaM(now, "mudou aqui: " + NomeM(c) + " " + EstM(EstDe(antes, c)) + " -> " + EstM(EstDe(eu, c)));
                antes = eu; try { DetectaVars(now); } catch { }
                byte[] p = PacoteMissao(eu); if (SouHost) p[4] = 1; udpSend.Send(p, p.Length);
                if (ondeV == null || ondeV.Count == 0 || now - ondeMs > 10000) { ondeV = OndeVars(); ondeMs = now; } Dictionary<uint, float> vs = LeVars(ondeV); if (vs == null) ondeV = null;
                else
                {
                    float w; foreach (KeyValuePair<uint, float> k in vs) if (NomeV(k.Key).Length > 8) if (varsAntes == null ? k.Value != 0 : !varsAntes.TryGetValue(k.Key, out w) || w != k.Value) AnotaM(now, "variavel aqui: " + NomeV(k.Key) + " = " + k.Value);
                    varsAntes = vs; Dictionary<uint, float> m1 = new Dictionary<uint, float>(), m2 = new Dictionary<uint, float>(); uint lv = Cod(LIVRO);
                    foreach (KeyValuePair<uint, float> k in vs) if (k.Key == lv || NomeV(k.Key).Length > 8) m1[k.Key] = k.Value; else if (k.Value != 0) m2[k.Key] = k.Value;
                    if (m1.Count > 0) { p = PacoteVars(SouHost, m1); udpSend.Send(p, p.Length); }
                    if (SouHost) { List<uint> ks = new List<uint>(m2.Keys); for (int i = 0; i < ks.Count; i += 120) { Dictionary<uint, float> pd = new Dictionary<uint, float>(); for (int z = i; z < ks.Count && z < i + 120; z++) pd[ks[z]] = m2[ks[z]]; p = PacoteVars(true, pd); p[5] = 1; udpSend.Send(p, p.Length); } }
                }
                Dictionary<uint, int> ele;
                lock (missaoLock) { ele = now - missaoMs < 5000 ? missaoRec : null; }
                if (ele == null) { MissaoInfo = "esperando"; passoM = null; continue; }
                // Convidado copia: host sem mudar ha 1,5 s, eu no mundo ha 3 s.
                if (eleAntes == null || DifereM(eleAntes, ele).Count > 0) { eleAntes = ele; eleMs = now; }
                if (SouHost || !OutroHost) passoM = null;
                else if (OutroDia(now)) passoM = null;
                else if (passoM == null && now - eleMs >= 1500 && now - euMs >= 3000) passoM = ProximoPasso(eu, ele);
                AmigosAqui = Amigos(eu); AmigosLa = Amigos(ele); SaveAdiante(now, eu, ele);
                List<string> l = new List<string>();
                // Amigo diferente nao conta como missao diferente.
                foreach (uint c in DifereM(eu, ele)) if (EstDe(eu, c) < 32 && EstDe(ele, c) < 32) l.Add(NomeM(c) + ": aqui=" + EstM(EstDe(eu, c)) + " parceiro=" + EstM(EstDe(ele, c)));
                l.Sort();
                string s = string.Join("|", l.ToArray());
                // So avisa se continuar igual por 3 s.
                if (s != cand) { cand = s; candMs = now; }
                if (now - candMs < 3000) continue;
                MissaoDif = l.Count; MissaoInfo = l.Count == 0 ? "IGUAIS" : "DIFERENTES(" + l.Count + ")";
                if (s == dito) continue;
                lock (Avisos)
                {
                    if (l.Count == 0) { Avisos.Enqueue("MISSOES IGUAIS de novo."); AnotaM(now, "iguais de novo"); }
                    else
                    {
                        Avisos.Enqueue("MISSOES DIFERENTES nos dois PCs: " + l.Count);
                        for (int i = 0; i < l.Count; i++) { if (i < 6) Avisos.Enqueue("  " + l[i]); AnotaM(now, "diferente: " + l[i]); }
                    }
                }
                dito = s;
            }
            catch { Thread.Sleep(200); }
        }
    }
    public string[] PegaAvisos() { lock (Avisos) { string[] a = Avisos.ToArray(); Avisos.Clear(); return a; } }

    // ===== BATALHA (v1.6.33) =====
    // O host entrou em batalha: o convidado, na mesma area e livre, comeca
    // a mesma (F8 do kit batalha). Cada um luta a sua: golpes ainda NAO
    // sao iguais. Pacote SPB1 (72 bytes): +4 e host, +5 estado, +8 numero
    // desta batalha, +12 codigo, +16 area, +24 nome do grupo de inimigos.
    // v1.6.35 (120 bytes): +72 nome do gatilho. Luta com roteiro (como a da
    // Annie) comeca por um script do gatilho, e e ele que tira os inimigos
    // da rua. O convidado dispara o gatilho dele em vez de comecar a luta.
    public static uint VT_GATILHO = 0xBFD29C, ENTRA_GAT = 0x764230;
    public volatile bool GatilhoOn = false, CenaOn = false;
    // v1.6.41: cenas do jogo (showtime): componente 0x3E, +0x18 conversa,
    // +0x348 estado (0 fora, 1 carregando, 2 pronta, 3 comecando, 4
    // tocando), +0x4C4 vai tocar quando carregar. Luta com roteiro e aberta
    // por uma cena (s_10211_show_prefight). O comando 7 conta como ataque ao
    // grupo e o jogo punha a cena na fila: outra luta depois.
    public static uint TOCA_CENA = 0x85D7E0, VT_CENA = 0xBDD814;
    string cvNome = "", batCena = ""; long cvMs = -100000, cenaMinha = 0; uint batCv = 0; bool cvTocando = false, cvVista = false;
    string NomeCena(long c) { if (c == 0 || ReadU32(c) != VT_CENA || ReadU32(c + 0x10) != 4) return ""; long r = ReadU32(c + 0x0C); byte[] b = r == 0 || ReadU32(r) != 0xBFB3C4 ? null : ReadRaw(r + 0x30, 48); string n = b == null ? "" : NomeDe(b, 0, 47); return n.StartsWith("s_") && n.IndexOf("_show_") > 0 ? n : ""; }
    void VeCena(long now)
    {
        if (!CenaOn) return; bool toca = false; uint q = Math.Min(ReadU32(LISTAS + 0x3E * 20), 300);
        for (uint i = 0; i < q; i++)
        {
            long c = ItemL(0x3E, i); if (c == 0) continue; uint e = ReadU32(c + 0x348); if (e != 3 && e != 4) continue;
            string n = NomeCena(c); if (n == "") continue;
            if (!cvTocando || n != cvNome) { byte[] b = ReadRaw(c + 0x18, 48); AnotaB(now, "cena " + n + " tocando (" + (b == null ? "?" : NomeDe(b, 0, 47)) + ")"); }
            toca = true; cvVista = true; cvMs = now; cvNome = n; break;
        }
        if (!toca && cvTocando) AnotaB(now, "cena acabou"); cvTocando = toca;
    }
    long AchaCena(string nome) { if (nome == "") return 0; uint q = Math.Min(ReadU32(LISTAS + 0x3E * 20), 300); for (uint i = 0; i < q; i++) { long c = ItemL(0x3E, i); if (NomeCena(c) == nome) return c; } return 0; }
    const uint VT_PALCO = 0xBD203C, ACHA_B = 0x8BBA70, COMECA_B = 0x8103B0, ACHA_R = 0x704670;
    static readonly byte[] INI_REG = { 0x55, 0x8B, 0xEC, 0x8B, 0x4D, 0x08, 0x8B, 0x55, 0x0C };
    static readonly byte[] INI_COMECA = { 0x55, 0x8B, 0xEC, 0x51, 0x56, 0x8B, 0xF1, 0x8B, 0x06, 0x8B, 0x50, 0x48, 0xFF, 0xD2 };
    static readonly byte[] INI_ACHA = { 0x55, 0x8B, 0xEC, 0x56, 0x68, 0x68, 0xFE, 0x0C, 0x02 };
    public static uint LISTAS = 0x1F70FC4;
    public volatile bool BatalhaOn = false;
    public volatile int BatalhasAqui = 0, BatalhasSeguidas = 0, BatalhaFalhas = 0;
    public volatile string BatalhaInfo = "fora";
    public List<string> Batalhas = new List<string>();
    class AvisoB { public string Grupo, Gatilho, Cena; public bool Host; public int Estado, Area; public uint Num, Cod; public long Ms; }
    volatile AvisoB batDele = null;
    bool batDentro = false; uint batNum = 0, batCod = 0, batFeita = 0, batRes = 0; int batArea = 0, areaBoa = 0, batTent = 0; long batEnvio = -10000, batTentou = -10000; public static int ESPERA_GAT = 6000; bool gatAviso = false; uint batGat = 0, gatVolta = 0; long gatMs = 0, gatLivre = 0, paradoMs = 0; bool gatEspera = false, paradoAviso = false; List<float[]> andei = new List<float[]>(); int andeiArea = 0; long andeiMs = -10000, vigia = 0, vigiaMs = 0; string vigiaNome = "", vigiaAnt = ""; bool batRot = false; string batGatilho = ""; string batGrupo = "", batLuta = "", batEspera = "";
    void AnotaB(long now, string s) { if (Batalhas.Count < 3000) Batalhas.Add(DateTime.Now.ToString("HH:mm:ss.fff") + " t=" + now + " " + s); }
    long ItemL(uint tipo, uint i) { if (ReadU32(LISTAS + tipo * 20) <= i) return 0; long l = ReadU32(LISTAS + 12 + tipo * 20); return l == 0 ? 0 : ReadU32(l + 4 * i); }
    long Palco() { long p = ItemL(0x42, 0); return p != 0 && ReadU32(p) == VT_PALCO ? p : 0; }
    // Grupo de inimigos da rua: tem o componente 0x31 ativo.
    static string NomeDe(byte[] b, int de, int max) { int n = 0; while (n < max && b[de + n] >= 32 && b[de + n] < 127) n++; return System.Text.Encoding.ASCII.GetString(b, de, n); }
    bool EGrupo(long r) { long c = ReadU32(r + 0x60); for (int k = 0; k < 80 && c != 0; k++) { if (ReadU32(c + 4) == 0x31) return ReadU32(c + 0x10) == 4; c = ReadU32(c + 0x14); } return false; }
    string GrupoDe(uint id, uint ser)
    {
        long tb = ReadU32(0x1F74CA8); uint i = ser & 0xFFFF; if (tb == 0 || i >= 1500 || id == 0xFFFFFFFF) return "";
        byte[] e = ReadRaw(tb + i * 0x18, 16); if (e == null || BitConverter.ToUInt32(e, 8) != id || BitConverter.ToUInt32(e, 12) != ser) return "";
        long r = BitConverter.ToUInt32(e, 0); byte[] b = r == 0 || ReadU32(r) != 0xBFB3C4 ? null : ReadRaw(r + 0x30, 48);
        return b == null ? "" : NomeDe(b, 0, 47);
    }
    long CompB(long r, uint qual) { long c = ReadU32(r + 0x60); for (int k = 0; k < 80 && c != 0; k++) { if (ReadU32(c + 4) == qual) return c; c = ReadU32(c + 0x14); } return 0; }
    // nome vazio: o menor gatilho de roteiro em volta do grupo e de algum
    // lugar por onde andei (v1.6.36: a conversa leva o Kid pra longe antes
    // da luta). andou = null: so em volta do grupo.
    string AchaGatilho(string nome, List<float[]> andou, string grupo, out long comp)
    {
        comp = 0; string melhor = ""; float tam = 1e9f, gx = 0, gy = 0; bool temG = false;
        long tb = ReadU32(0x1F74CA8); byte[] t = tb == 0 ? null : ReadRaw(tb, 1500 * 0x18); if (t == null) return "";
        List<byte[]> l = new List<byte[]>(); List<long> lr = new List<long>(); List<string> ln = new List<string>();
        for (int i = 0; i < 1500; i++)
        {
            long r = BitConverter.ToUInt32(t, i * 0x18); if (r == 0) continue;
            byte[] b = ReadRaw(r, 0x60); if (b == null || BitConverter.ToUInt32(b, 0) != 0xBFB3C4) continue;
            string n = NomeDe(b, 0x30, 47);
            if (grupo != "" && n == grupo) { gx = BitConverter.ToSingle(b, 0x10); gy = BitConverter.ToSingle(b, 0x18); temG = true; }
            if (nome != "" ? n != nome : !n.StartsWith("s_") || n.IndexOf("_tr_") < 0 || n.IndexOf("_tr_bs") >= 0 || n.IndexOf("ftravel") >= 0 || n.IndexOf("_bark") >= 0) continue;
            l.Add(b); lr.Add(r); ln.Add(n);
        }
        if (nome == "" && !temG) return "";
        for (int i = 0; i < l.Count; i++)
        {
            long c = CompB(lr[i], 0x32); if (c == 0 || ReadU32(c) != VT_GATILHO) continue;
            if (nome != "") { if (ReadU32(c + 0x10) == 4 && ReadU32(c + 0x1CC) != 0 && ReadU32(c + 0x30) != 0) { comp = c; return nome; } continue; }
            float mx = ReadF(c + 0x70) + 1.5f, my = ReadF(c + 0x78) + 1.5f, px = BitConverter.ToSingle(l[i], 0x10), py = BitConverter.ToSingle(l[i], 0x18);
            if (!(Math.Abs(gx - px) <= mx && Math.Abs(gy - py) <= my) || mx * my >= tam) continue;
            bool passei = andou == null; if (!passei) foreach (float[] a in andou) if (Math.Abs(a[0] - px) <= mx && Math.Abs(a[1] - py) <= my) { passei = true; break; }
            if (!passei) continue;
            tam = mx * my; comp = c; melhor = ln[i];
        }
        return melhor;
    }
    bool AchaGrupo(string nome, out uint id, out uint ser)
    {
        id = 0xFFFFFFFF; ser = 0xFFFFFFFF; if (nome == "") return false;
        long tb = ReadU32(0x1F74CA8); byte[] t = tb == 0 ? null : ReadRaw(tb, 1500 * 0x18); if (t == null) return false;
        for (int i = 0; i < 1500; i++)
        {
            long r = BitConverter.ToUInt32(t, i * 0x18); if (r == 0) continue;
            byte[] b = ReadRaw(r, 0x60); if (b == null || BitConverter.ToUInt32(b, 0) != 0xBFB3C4 || NomeDe(b, 0x30, 47) != nome || !EGrupo(r)) continue;
            id = BitConverter.ToUInt32(t, i * 0x18 + 8); ser = BitConverter.ToUInt32(t, i * 0x18 + 12); return true;
        }
        return false;
    }
    string Lutadores()
    {
        List<string> l = new List<string>(); uint q = Math.Min(ReadU32(LISTAS + 0x43 * 20), 40);
        for (uint i = 0; i < q; i++)
        {
            long o = ItemL(0x43, i); if (o == 0 || ReadU32(o + 0x10) != 4) continue;
            long r = ReadU32(o + 0x0C); if (r == 0 || ReadU32(r) != 0xBFB3C4) continue;
            byte[] b = ReadRaw(r + 0x30, 48); if (b == null) continue;
            int n = 0; while (n < 47 && b[n] >= 32 && b[n] < 127) n++;
            string v = "?"; long c = ReadU32(r + 0x60);
            for (int k = 0; k < 80 && c != 0; k++) { if (ReadU32(c + 4) == 19) { v = Math.Round(ReadF(c + 0x18), 1).ToString(System.Globalization.CultureInfo.InvariantCulture); break; } c = ReadU32(c + 0x14); }
            l.Add(ReadU32(o + 0x34).ToString("X2") + "=" + System.Text.Encoding.ASCII.GetString(b, 0, n) + "(" + v + ")");
        }
        l.Sort(string.CompareOrdinal); return string.Join(" ", l.ToArray());
    }
    static byte[] PacoteBatalha(bool host, int estado, uint num, uint cod, int area, string grupo, string gatilho, string cena)
    {
        byte[] p = new byte[168]; byte[] cv = System.Text.Encoding.ASCII.GetBytes(cena); Array.Copy(cv, 0, p, 120, Math.Min(47, cv.Length)); byte[] q = System.Text.Encoding.ASCII.GetBytes(gatilho); Array.Copy(q, 0, p, 72, Math.Min(47, q.Length)); byte[] g = System.Text.Encoding.ASCII.GetBytes(grupo); Array.Copy(g, 0, p, 24, Math.Min(47, g.Length)); p[0] = 0x53; p[1] = 0x50; p[2] = 0x42; p[3] = 0x31; p[4] = (byte)(host ? 1 : 0); p[5] = (byte)estado;
        Array.Copy(BitConverter.GetBytes(num), 0, p, 8, 4); Array.Copy(BitConverter.GetBytes(cod), 0, p, 12, 4); Array.Copy(BitConverter.GetBytes(area), 0, p, 16, 4);
        return p;
    }
    bool RecebeBatalha(byte[] b)
    {
        if (b.Length != 168 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x42 || b[3] != 0x31) return false;
        batDele = new AvisoB { Grupo = NomeDe(b, 24, 47), Gatilho = NomeDe(b, 72, 47), Cena = NomeDe(b, 120, 47), Host = b[4] == 1, Estado = b[5], Num = BitConverter.ToUInt32(b, 8), Cod = BitConverter.ToUInt32(b, 12), Area = BitConverter.ToInt32(b, 16), Ms = clock.ElapsedMilliseconds };
        return true;
    }
    string OndeEu() { return ChainValid ? ReadF(recKid + 0x10).ToString("0.0") + ";" + ReadF(recKid + 0x18).ToString("0.0") : "?"; }
    // Anota quando o gatilho liga/desliga ou alguem entra/sai dele.
    void Vigia(long now)
    {
        if (vigia == 0 || now - vigiaMs < 250) return; vigiaMs = now;
        byte[] b = ReadU32(vigia) == VT_GATILHO ? ReadRaw(vigia + 0x1CC, 0x114) : null; string s = "sumiu"; bool eu = false;
        if (b != null) { for (int i = 0; i < 32; i++) if (kidId != 0 && BitConverter.ToUInt32(b, 0x14 + i * 8) == kidId) eu = true; s = (BitConverter.ToUInt32(b, 0) != 0 ? "ligado" : "desligado") + (eu ? ", eu dentro" : ", eu fora"); }
        if (s != vigiaAnt) { vigiaAnt = s; AnotaB(now, "gatilho " + vigiaNome + ": " + s + " eu=" + OndeEu()); }
        if (b == null) vigia = 0;
    }
    int MandaB(uint cmd, int ms) { WriteU32(hdrQ, cmd); uint g = cmd; for (int i = 0; i < ms / 10 && running; i++) { Thread.Sleep(10); g = ReadU32(hdrQ); if (g == 3 || g == 4) break; } if (g == cmd) WriteU32(hdrQ, 0); return (int)g; }
    // Roda sempre, ate sem achar os personagens: ve, avisa e anota.
    void VeBatalha(long now)
    {
        long p = Palco(); uint e = p == 0 ? 0 : ReadU32(p + 0x20); bool muda = false;
        if (e == 0 && !batDentro && ChainValid && MyAreaCode > 0) 
        {
            areaBoa = MyAreaCode;
            if (andeiArea != areaBoa) { andeiArea = areaBoa; andei.Clear(); vigia = 0; }
            // 10 min, um ponto a cada 200 ms, so quando anda.
            float ax = ReadF(recKid + 0x10), ay = ReadF(recKid + 0x18);
            if (now - andeiMs >= 200 && !float.IsNaN(ax) && !float.IsNaN(ay) && (andei.Count == 0 || Math.Abs(ax - andei[andei.Count - 1][0]) + Math.Abs(ay - andei[andei.Count - 1][1]) > 0.3f)) { andeiMs = now; andei.Add(new float[] { ax, ay }); if (andei.Count > 3000) andei.RemoveAt(0); }
        }
        Vigia(now); VeCena(now);
        if (e != 0)
        {
            // Em batalha nada e gravado nos personagens da rua.
            System.Threading.Interlocked.Exchange(ref seguraAte, now + 1500);
            long f = ReadU32(p + 0x98); uint cod = f == 0 ? 0 : ReadU32(f);
            if (!batDentro) { batDentro = true; muda = true; batNum = (uint)Environment.TickCount | 1; batArea = areaBoa; batCod = 0; batRes = 0; batLuta = ""; batGrupo = ""; batGatilho = ""; batRot = e >= 2; batCena = ""; BatalhasAqui++; BatalhaInfo = "em batalha"; AnotaB(now, "entrou aqui: estado=" + e + " area=" + batArea); lock (Avisos) Avisos.Enqueue("Batalha comecou neste PC."); }
            if (batRot && SouHost && muda && cvNome != "" && now - cvMs < 4000) { batCena = cvNome; AnotaB(now, "luta aberta pela cena " + cvNome); }
            if (cod != 0 && cod != batCod) { batCod = cod; muda = true; AnotaB(now, "batalha=" + cod.ToString("X8")); }
            if (batGrupo == "") { batGrupo = GrupoDe(ReadU32(p + 0x138), ReadU32(p + 0x13C)); if (batGrupo != "") { muda = true; AnotaB(now, "grupo da rua=" + batGrupo); if (batRot && SouHost) { long gc; string como = " (passei nele)"; batGatilho = AchaGatilho("", andei, batGrupo, out gc); if (batGatilho == "") { como = " (so pelo grupo)"; batGatilho = AchaGatilho("", null, batGrupo, out gc); } AnotaB(now, "luta com roteiro, gatilho=" + (batGatilho == "" ? "NAO achado" : batGatilho + como) + " eu=" + OndeEu() + " pontos=" + andei.Count); if (gc != 0) { vigia = gc; vigiaNome = batGatilho; vigiaAnt = ""; } } } }
            uint r = ReadU32(p + 0x30); if (r != 0) batRes = r;
            string l = Lutadores(); if (l != batLuta) { batLuta = l; AnotaB(now, "luta " + l); }
        }
        else if (batDentro) { batDentro = false; muda = true; BatalhaInfo = "fora"; string x = batRes == 1 ? "ganhou" : batRes == 2 ? "perdeu" : "resultado " + batRes; AnotaB(now, "saiu aqui: " + x + " eu=" + OndeEu()); lock (Avisos) Avisos.Enqueue("Batalha acabou neste PC: " + x + "."); }
        if (muda || now - batEnvio >= 400) { batEnvio = now; byte[] k = PacoteBatalha(SouHost, batDentro ? 1 : 0, batNum, batCod, batArea, batGrupo, batGatilho, batCena); udpSend.Send(k, k.Length); }
    }
    void EsperaB(long now, string s) { if (s == batEspera) return; batEspera = s; AnotaB(now, "host em batalha, esperando: " + s); }
    void AvisaParado(long now, long dt)
    {
        EsperaB(now, "jogo parado (outra janela na frente, aviso ou menu)"); paradoMs += dt;
        if (paradoMs >= 3000 && !paradoAviso) { paradoAviso = true; lock (Avisos) Avisos.Enqueue("O host esta em batalha. Clique na janela do jogo neste PC e feche avisos e menus pra entrar."); }
    }
    // v1.6.49: a luta do host tem cena, mas aqui nao existe nem a cena nem o
    // gatilho: este save ja passou por ela e os inimigos nao existem mais.
    // Entrar pelo comando abriria uma luta sem inimigos. Confere por uns 5 s.
    uint jaNum = 0; int jaVezes = 0; public volatile int LutasRecusadas = 0;
    bool JaPassou(long now, AvisoB d)
    {
        if (!CenaOn || d.Cena == "" || batCv == d.Num || batGat == d.Num || AchaCena(d.Cena) != 0) return false;
        if (GatilhoOn && d.Gatilho != "") { long gc; AchaGatilho(d.Gatilho, null, "", out gc); if (gc != 0) return false; }
        if (jaNum != d.Num) { jaNum = d.Num; jaVezes = 0; }
        if (++jaVezes < 5) { EsperaB(now, "a cena da luta nao existe aqui, conferindo"); return true; }
        batFeita = d.Num; LutasRecusadas++; AnotaB(now, "NAO entrei: sem a cena " + d.Cena + " e sem o gatilho, este save ja passou desta luta");
        lock (Avisos) Avisos.Enqueue("SAVE DIFERENTE: esta luta ja foi feita no save deste PC. Carregue o mesmo save do host.");
        return true;
    }
    void SegueBatalha(long now)
    {
        AvisoB d = batDele;
        if (SouHost || !BatalhaOn || !QuebraOn || d == null || !d.Host || d.Estado == 0 || d.Cod == 0 || d.Num == batFeita || now - d.Ms > 1500) { batEspera = ""; paradoAviso = false; paradoMs = 0; return; }
        if (batDentro && (batGat == d.Num || batCv == d.Num) && gatEspera) { batFeita = d.Num; BatalhasSeguidas++; AnotaB(now, "entrei pelo roteiro, igual ao host"); lock (Avisos) Avisos.Enqueue("Entrei na mesma batalha, igual ao host."); return; }
        if (batDentro) { batFeita = d.Num; AnotaB(now, "host entrou em " + d.Cod.ToString("X8") + ", mas eu ja estava em " + batCod.ToString("X8")); return; }
        if (d.Area <= 0 || d.Area != MyAreaCode) { EsperaB(now, "area diferente, minha=" + MyAreaCode + " host=" + d.Area); return; }
        if ((batGat == d.Num || batCv == d.Num) && gatEspera)
        {
            // v1.6.38: o roteiro do gatilho e que vai abrir a luta. Com um
            // aviso na tela (Pressione N) ele fica na fila, sem prazo, e abre
            // depois. Entao, disparado o gatilho, NUNCA usar o comando: a luta
            // sairia duas vezes. So pede pra fechar o aviso.
            uint v = ReadU32(hdrQ + 12); long dt = Math.Min(now - gatMs, 500); gatMs = now; bool roda = v != gatVolta; gatVolta = v;
            if (!roda) { AvisaParado(now, dt); return; }
            paradoMs = 0;
            if (!KidLivre() || cvTocando) { gatLivre = 0; cvVista = true; EsperaB(now, "cena antes da luta"); return; }
            EsperaB(now, "o roteiro abrir a luta"); gatLivre += dt;
            // A cena nem comecou: tenta o gatilho. Se ela ainda carrega, espera mais.
            if (batGat != d.Num && !cvVista && gatLivre >= ESPERA_GAT * (ReadU32(cenaMinha + 0x4C4) == 0 ? 1 : 4)) { gatEspera = false; AnotaB(now, "a cena nao comecou, estado=" + ReadU32(cenaMinha + 0x348) + ", tento o gatilho"); return; }
            if (gatLivre >= ESPERA_GAT && !gatAviso) { gatAviso = true; AnotaB(now, "o gatilho ainda nao abriu a luta, deve ter aviso na tela"); lock (Avisos) Avisos.Enqueue("A luta ainda nao abriu. Se tiver mensagem na tela do jogo, feche."); }
            return;
        }
        if (now - batTentou < 1000) return;
        if (!KidLivre()) { EsperaB(now, "personagem ocupado"); return; }
        if (ReadU32(hdrQ + 12) < 60 || ReadU32(hdrQ + 8) != 1) { EsperaB(now, "desvio ainda comecando"); return; }
        uint antes = ReadU32(hdrQ + 12); for (int i = 0; i < 5 && ReadU32(hdrQ + 12) == antes; i++) Thread.Sleep(100);
        long p = Palco();
        if (ReadU32(hdrQ + 12) == antes) { AvisaParado(now, 500); return; }
        paradoMs = 0;
        if (p == 0 || ReadU32(p + 0x20) != 0 || !PodeEscrever()) { EsperaB(now, "jogo parado ou porta"); return; }
        batTentou = now;
        if (JaPassou(now, d)) return;
        if (CenaOn && d.Cena != "" && batCv != d.Num && batGat != d.Num)
        {
            batCv = d.Num; gatEspera = false; uint qi, qs; long cn = AchaCena(d.Cena); bool temQ = d.Grupo == "" || AchaGrupo(d.Grupo, out qi, out qs);
            if (cn == 0 || !temQ) AnotaB(now, "cena " + d.Cena + (cn == 0 ? " NAO achada" : " achada") + (temQ ? "" : ", grupo NAO achado"));
            else
            {
                System.Threading.Interlocked.Exchange(ref seguraAte, clock.ElapsedMilliseconds + 2500);
                uint e0 = ReadU32(cn + 0x348); WriteU32(hdrQ + 16, (uint)cn); cvVista = false; cenaMinha = cn; int g = MandaB(10, 3000);
                AnotaB(now, "toquei a cena do host: " + d.Cena + " resposta=" + g + " estado=" + e0 + ">" + ReadU32(cn + 0x348) + " carregando=" + ReadU32(cn + 0x4C4));
                if (g == 3) { gatEspera = true; gatAviso = false; gatMs = clock.ElapsedMilliseconds; gatLivre = 0; gatVolta = 0; return; }
            }
        }
        if (GatilhoOn && d.Gatilho != "" && batGat != d.Num)
        {
            long gc; AchaGatilho(d.Gatilho, null, "", out gc); if (gc != 0) { vigia = gc; vigiaNome = d.Gatilho; vigiaAnt = ""; } batGat = d.Num; gatEspera = false;
            if (gc == 0 || kidId == 0) AnotaB(now, "gatilho " + d.Gatilho + " desligado ou nao achado, vou pelo comando");
            else
            {
                System.Threading.Interlocked.Exchange(ref seguraAte, clock.ElapsedMilliseconds + 2500);
                WriteU32(hdrQ + 16, (uint)gc); WriteU32(hdrQ + 20, kidId); WriteU32(hdrQ + 24, kidSer);
                uint usos = ReadU32(gc + 0x30); int g = MandaB(8, 3000);
                AnotaB(now, "disparei o gatilho " + d.Gatilho + " resposta=" + g + " usos=" + (int)usos + ">" + (int)ReadU32(gc + 0x30) + " dentro=" + ReadU32(gc + 0x304) + "/" + ReadU32(gc + 0x308));
                if (g == 3) { gatEspera = true; gatAviso = false; gatMs = clock.ElapsedMilliseconds; gatLivre = 0; gatVolta = 0; return; }
            }
        }
        uint gi, gs; bool temG = AchaGrupo(d.Grupo, out gi, out gs);
        System.Threading.Interlocked.Exchange(ref seguraAte, clock.ElapsedMilliseconds + 2500);
        WriteU32(hdrQ + 16, (uint)p); WriteU32(hdrQ + 20, d.Cod); WriteU32(hdrQ + 24, ReadU32(0xDEFF9C)); WriteU32(hdrQ + 0x24, gi); WriteU32(hdrQ + 0x28, gs);
        WriteU32(hdrQ, 7);
        uint c = 7; for (int i = 0; i < 300 && running; i++) { Thread.Sleep(10); c = ReadU32(hdrQ); if (c == 3 || c == 4) break; }
        if (c == 7) WriteU32(hdrQ, 0);
        bool ok = c == 3 && ReadU32(p + 0x20) != 0; batTent = ok ? 0 : batTent + 1;
        AnotaB(now, "igual ao host: batalha " + d.Cod.ToString("X8") + " grupo=" + (d.Grupo == "" ? "nenhum" : d.Grupo + (temG ? " achado" : " NAO achado")) + " resposta=" + c + " ok=" + ok);
        // Comecou pelo comando: o gatilho nao pode disparar a mesma luta depois.
        if (ok && GatilhoOn && d.Gatilho != "")
        {
            long gc; AchaGatilho(d.Gatilho, null, "", out gc);
            if (gc == 0) AnotaB(now, "gatilho ja estava desligado");
            else { WriteU32(hdrQ + 16, (uint)gc); int g = MandaB(9, 3000); AnotaB(now, "desliguei o gatilho " + d.Gatilho + " resposta=" + g + " ligado=" + ReadU32(gc + 0x1CC)); }
        }
        if (ok) { BatalhasSeguidas++; batFeita = d.Num; lock (Avisos) Avisos.Enqueue("Entrei na mesma batalha, igual ao host."); }
        else { BatalhaFalhas++; if (batTent >= 3) { batFeita = d.Num; batTent = 0; } }
    }

    // ===== VIDA DOS INIMIGOS IGUAL (v1.6.42) =====
    // Cada PC soma o dano que os inimigos levaram AQUI (sem contar o que veio
    // do parceiro) e manda o total por vaga. O outro tira a diferenca com a
    // funcao de dano do jogo, com o sinal 0x800 (dano exato, sem defesa).
    // Por total: pacote perdido ou repetido nao erra a conta. Vagas 4 a 12
    // sao inimigos. Pacote SPL1: +4 codigo, +8 numero da batalha, +12
    // quantos, e 16 bytes cada: vaga, geracao, nome (soma), dano.
    class Inim { public string Nome; public uint Vaga, Ger; public long Vida; public float Ult, Meu, Apl, Emp, Visto; public int Tent; public long Espera, VistoMs; }
    class DanoDele { public uint Num, Cod; public byte[] B; }
    public volatile bool VidaOn = false;
    public volatile int GolpesDaqui = 0, GolpesDele = 0, GolpesRuins = 0;
    // v1.6.43: o golpe do parceiro derrubou o ultimo inimigo: o jogo so
    // conferia a vitoria no fim da vez de quem joga aqui. Pede pra conferir.
    public static uint CONFERE_B = 0x80BE90; public volatile bool FimOn = false; public volatile int FinsPedidos = 0; bool caiuDele = false; int fimTent = 0;
    public static int QUIETO = 700, CAINDO = 2500;
    volatile DanoDele danoDele = null; Dictionary<uint, Inim> inims = new Dictionary<uint, Inim>();
    HashSet<uint> usados = new HashSet<uint>(); uint vMinha = 0, vDele = 0, vGira = 0; long quieto = 0, vEnvio = -10000, vFim = -10000; byte[] vPac = null;
    static uint SomaNome(string n) { uint h = 2166136261; foreach (char c in n) h = unchecked((h ^ (byte)c) * 16777619); return h; }
    static string Nu(float v) { return Math.Round(v, 1).ToString(System.Globalization.CultureInfo.InvariantCulture); }
    static byte[] GolpeVida(float dano) { byte[] b = new byte[0x64]; Array.Copy(BitConverter.GetBytes(dano), 0, b, 0, 4); b[0x1C] = 1; b[0x29] = 0x08; return b; }
    byte[] PacoteVida()
    {
        List<Inim> l = new List<Inim>(inims.Values); byte[] p = new byte[16 + 16 * l.Count]; p[0] = 0x53; p[1] = 0x50; p[2] = 0x4C; p[3] = 0x31;
        Array.Copy(BitConverter.GetBytes(batCod), 0, p, 4, 4); Array.Copy(BitConverter.GetBytes(batNum), 0, p, 8, 4); Array.Copy(BitConverter.GetBytes(l.Count), 0, p, 12, 4);
        for (int i = 0; i < l.Count; i++) { int o = 16 + 16 * i; Array.Copy(BitConverter.GetBytes(l[i].Vaga), 0, p, o, 4); Array.Copy(BitConverter.GetBytes(l[i].Ger), 0, p, o + 4, 4); Array.Copy(BitConverter.GetBytes(SomaNome(l[i].Nome)), 0, p, o + 8, 4); Array.Copy(BitConverter.GetBytes(l[i].Meu), 0, p, o + 12, 4); }
        return p;
    }
    bool RecebeVida(byte[] b)
    {
        if (b.Length < 16 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x4C || b[3] != 0x31) return false;
        int n = BitConverter.ToInt32(b, 12); if (n < 0 || n > 16 || b.Length != 16 + 16 * n) return true;
        danoDele = new DanoDele { Cod = BitConverter.ToUInt32(b, 4), Num = BitConverter.ToUInt32(b, 8), B = b };
        return true;
    }
    // ===== VIDA DO KID E DO BUTTERS IGUAL (v1.6.46) =====
    // O Butters daqui e o Kid do parceiro, e o Kid daqui e o Butters de la.
    // Cada PC soma o que cada um perdeu AQUI menos o que recuperou (Net), em
    // parte da vida cheia, pra dar certo com vidas cheias diferentes. O outro
    // aplica a diferenca. Quem ja caiu nao leva mais nada, e quem esta com a
    // vida cheia nao recupera mais: ai a conta e dada como feita. Se tudo ja
    // foi aplicado e ainda assim ficou diferente, vale a vida do host.
    // Pacote SPK1 (56): +4 codigo, +8 numero, +12 fase, e 20 bytes para a vaga
    // 0 e para a 1: tem (1/0), vida, Net, Apl, vida cheia.
    class Ali { public string Nome; public uint Vaga, Id, Ser; public long Vida; public float Ult, Max, Net, Apl; public int Tent; public long Espera; }
    class AliDele { public uint Num, Cod, Fase; public float[] Vida = new float[2], Net = new float[2], Apl = new float[2]; public bool[] Tem = new bool[2]; public long Ms; }
    public static uint LEVANTA = 0x8B20F0;
    public volatile bool AliadoOn = false; bool caiuAli = false;
    public volatile int AliDanos = 0, AliCuras = 0, AliLevantou = 0, AliIguais = 0, AliRuins = 0;
    volatile AliDele aliDele = null; Ali[] alis = new Ali[2]; float[] netVisto = new float[2]; long aMuda = 0, aEnvio = -10000; bool aAviso = false;
    byte[] PacoteAli(uint fase)
    {
        byte[] p = new byte[56]; p[0] = 0x53; p[1] = 0x50; p[2] = 0x4B; p[3] = 0x31;
        Array.Copy(BitConverter.GetBytes(batCod), 0, p, 4, 4); Array.Copy(BitConverter.GetBytes(batNum), 0, p, 8, 4); Array.Copy(BitConverter.GetBytes(fase), 0, p, 12, 4);
        for (int i = 0; i < 2; i++)
        {
            Ali x = alis[i]; if (x == null) continue; int o = 16 + 20 * i; p[o] = 1;
            Array.Copy(BitConverter.GetBytes(x.Ult / x.Max), 0, p, o + 4, 4); Array.Copy(BitConverter.GetBytes(x.Net), 0, p, o + 8, 4); Array.Copy(BitConverter.GetBytes(x.Apl), 0, p, o + 12, 4); Array.Copy(BitConverter.GetBytes(x.Max), 0, p, o + 16, 4);
        }
        return p;
    }
    bool RecebeAli(byte[] b)
    {
        if (b.Length < 4 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x4B || b[3] != 0x31) return false;
        if (b.Length != 56) return true;
        AliDele d = new AliDele { Cod = BitConverter.ToUInt32(b, 4), Num = BitConverter.ToUInt32(b, 8), Fase = BitConverter.ToUInt32(b, 12), Ms = clock.ElapsedMilliseconds };
        for (int i = 0; i < 2; i++)
        {
            int o = 16 + 20 * i; d.Tem[i] = b[o] == 1; d.Vida[i] = BitConverter.ToSingle(b, o + 4); d.Net[i] = BitConverter.ToSingle(b, o + 8); d.Apl[i] = BitConverter.ToSingle(b, o + 12);
            if (float.IsNaN(d.Vida[i]) || d.Vida[i] < 0 || d.Vida[i] > 1.01f || float.IsNaN(d.Net[i]) || Math.Abs(d.Net[i]) > 1000 || float.IsNaN(d.Apl[i])) return true;
        }
        aliDele = d; return true;
    }
    static string NomeA(uint vaga) { return vaga == 0 ? "Kid" : "Butters"; }
    // Ve a vida dos dois. So conta o que muda na fase 10: no comeco e no fim
    // da luta e o proprio jogo que enche a vida.
    void VeAliados(long now, uint fase)
    {
        bool mudou = false;
        for (uint v = 0; v < 2; v++)
        {
            long r = FichaB(v), c = r == 0 ? 0 : CompB(r, 19); if (c == 0 || ReadU32(c) != VT_VIDA) continue;
            float vida = ReadF(c + 0x18), max = ReadF(c + 0x1C); if (float.IsNaN(vida) || float.IsNaN(max) || vida < 0 || max < 1 || max > 1e6f || vida > max + 1) continue;
            Ali x = alis[v]; uint id = ReadU32(r + 0x68), ser = ReadU32(r + 0x6C);
            if (x == null) { byte[] b = ReadRaw(r + 0x30, 48); x = new Ali { Vaga = v, Nome = b == null ? "?" : NomeDe(b, 0, 47), Id = id, Ser = ser, Vida = c, Ult = vida, Max = max }; alis[v] = x; mudou = true; AnotaB(now, NomeA(v) + " " + x.Nome + " vida=" + Nu(vida) + " de " + Nu(max)); continue; }
            if (x.Id != id || x.Ser != ser || x.Vida != c) { x.Id = id; x.Ser = ser; x.Vida = c; x.Ult = vida; x.Max = max; mudou = true; AnotaB(now, NomeA(v) + " trocou: vida=" + Nu(vida) + " de " + Nu(max)); continue; }
            x.Max = max; if (Math.Abs(vida - x.Ult) < 0.01f) continue;
            if (fase == 10) { x.Net += (x.Ult - vida) / max; AnotaB(now, NomeA(v) + " aqui: " + Nu(x.Ult) + ">" + Nu(vida)); mudou = true; quieto = 0; if (vida > 0) caiuAli = false; }
            x.Ult = vida;
        }
        if (mudou) aMuda = now;
        AliDele d = aliDele; bool junto = fase == 10 && d != null && vDele != 0 && d.Num == vDele && d.Cod == batCod && now - d.Ms < 3000 && alis[0] != null;
        Metade(now, junto ? (uint)alis[0].Vida : 0, junto && alis[1] != null ? (uint)alis[1].Vida : 0);
        if (mudou || now - aEnvio >= 200) { aEnvio = now; byte[] k = PacoteAli(fase); udpSend.Send(k, k.Length); }
    }
    // Manda pro jogo e confere. modo: 11 golpe, 14 vida.
    void MexeA(long now, long p, Ali x, uint cmd, float vida, uint poe, float parte, string que)
    {
        if (cmd == 11) { WriteRaw(hdrQ + 0x40, GolpeVida(vida)); WriteU32(hdrQ + 20, 0xFFFFFFFF); WriteU32(hdrQ + 24, 0xFFFFFFFF); }
        else { WriteRaw(hdrQ + 0x40, BitConverter.GetBytes(vida)); WriteRaw(hdrQ + 0x44, BitConverter.GetBytes(parte)); WriteU32(hdrQ + 20, poe); }
        WriteU32(hdrQ + 16, (uint)x.Vida); WriteU32(hdrQ + 0xB8, (uint)p); WriteU32(hdrQ + 0xB0, 0xFFFFFFFF); WriteU32(hdrQ + 0xB4, 0xFFFFFFFF);
        int g = MandaB(cmd, 1000); quieto = 0; aMuda = now; if (g != 3 && g != 4) Thread.Sleep(60);
        if (ReadU32(hdrQ + 0xB4) == 0xFFFFFFFF) { x.Espera = now + 500; if (g != 4) AnotaB(now, que + " sem resposta no " + NomeA(x.Vaga)); return; }
        float antes = ReadF(hdrQ + 0xB0), depois = ReadF(hdrQ + 0xB4);
        if (Math.Abs(antes - x.Ult) > 0.01f) x.Net += (x.Ult - antes) / x.Max;
        x.Ult = depois; bool igualando = que == "igualei com o host";
        if (Math.Abs(antes - depois) < 0.01f)
        {
            x.Tent++; x.Espera = now + 3000;
            if (x.Tent >= 4) { x.Tent = 0; AliRuins++; AnotaB(now, "o jogo nao aceitou: " + que + " no " + NomeA(x.Vaga) + ", vida=" + Nu(depois)); AliDele t = aliDele; if (!igualando && t != null) x.Apl = t.Net[1 - x.Vaga]; else x.Espera = now + 30000; }
            return;
        }
        x.Tent = 0; if (!igualando) x.Apl += (antes - depois) / x.Max;
        if (igualando) AliIguais++; else if (antes <= 0) AliLevantou++; else if (depois > antes) AliCuras++; else AliDanos++;
        if (depois <= 0) caiuAli = true;
        AnotaB(now, que + " no " + NomeA(x.Vaga) + ": " + Nu(antes) + ">" + Nu(depois) + (depois <= 0 ? " CAIU" : antes <= 0 ? " LEVANTOU" : ""));
    }
    void CuidaAliados(long now, long p, bool segura)
    {
        AliDele d = aliDele; if (!AliadoOn || d == null || d.Cod != batCod || d.Num != vDele || now - d.Ms > 3000) return;
        if (!aAviso) { aAviso = true; lock (Avisos) Avisos.Enqueue("Vida do Kid e do Butters igual nos dois PCs."); }
        for (int i = 0; i < 2; i++) if (d.Net[i] != netVisto[i]) { netVisto[i] = d.Net[i]; aMuda = now; }
        for (uint v = 0; v < 2; v++)
        {
            Ali x = alis[v]; uint o = 1 - v; if (x == null || !d.Tem[o] || now < x.Espera) continue;
            if (segura && v == 1) continue;
            // Na vez dele, ninguem cai: o menu ficaria aberto pra quem caiu.
            bool vez = ReadU32(p + 0x280) == x.Id && ReadU32(p + 0x284) == x.Ser;
            float pend = d.Net[o] - x.Apl, hp = pend * x.Max;
            if (x.Ult <= 0)
            {
                if (hp <= -0.9f) { MexeA(now, p, x, 14, 0, 0, Math.Min(1f, -pend), "parceiro recuperou"); return; }
                if (pend != 0) { x.Apl = d.Net[o]; aMuda = now; continue; }
            }
            else if (hp >= 0.9f)
            {
                float dano = hp >= x.Ult - 0.9f ? (float)Math.Ceiling(x.Ult) : (float)Math.Round(hp);
                if (vez) { dano = Math.Min(dano, (float)Math.Floor(x.Ult) - 1); if (dano < 1) continue; }
                MexeA(now, p, x, 11, dano, 0, 0, "golpe que o parceiro levou"); if (x.Ult <= 0) x.Apl = d.Net[o]; return;
            }
            else if (hp <= -0.9f)
            {
                if (x.Ult >= x.Max - 0.01f) { x.Apl = d.Net[o]; aMuda = now; continue; }
                MexeA(now, p, x, 14, Math.Min((float)Math.Round(-hp), x.Max - x.Ult), 0, 0, "parceiro recuperou"); if (x.Ult >= x.Max - 0.01f) x.Apl = d.Net[o]; return;
            }
            // Tudo aplicado dos dois lados e parado: vale a vida do host.
            if (SouHost || d.Fase != 10 || now - d.Ms > 1000 || now - aMuda < 2000 || Math.Abs(d.Apl[o] - x.Net) * x.Max >= 1f) continue;
            float alvo = d.Vida[o] * x.Max;
            if (alvo <= 0 && x.Ult > 0) { if (!vez) { MexeA(now, p, x, 11, (float)Math.Ceiling(x.Ult), 0, 0, "igualei com o host"); return; } }
            else if (alvo > 0 && x.Ult <= 0) { MexeA(now, p, x, 14, 0, 0, d.Vida[o], "igualei com o host"); return; }
            else if (Math.Abs(alvo - x.Ult) >= 1f) { MexeA(now, p, x, 14, Math.Max(1f, (float)Math.Round(alvo)), 1, 0, "igualei com o host"); return; }
        }
    }
    // Ve a vida de cada inimigo e soma o que ele perdeu aqui.
    bool VeVida(long now)
    {
        bool mudou = false; uint q = Math.Min(ReadU32(LISTAS + 0x43 * 20), 40);
        for (uint i = 0; i < q; i++)
        {
            long o = ItemL(0x43, i); if (o == 0 || ReadU32(o + 0x10) != 4) continue;
            uint vaga = ReadU32(o + 0x34); if (vaga < 4 || vaga > 12) continue;
            long r = ReadU32(o + 0x0C); if (r == 0 || ReadU32(r) != 0xBFB3C4) continue;
            byte[] b = ReadRaw(r + 0x30, 48); long c = CompB(r, 19); if (b == null || c == 0 || ReadU32(c) != VT_VIDA) continue;
            string n = NomeDe(b, 0, 47); float v = ReadF(c + 0x18); if (float.IsNaN(v) || v < 0 || v > 1e6f) continue;
            Inim x; inims.TryGetValue(vaga, out x);
            if (x == null || x.Vida != c || x.Nome != n || (x.Ult <= 0 && v > 0))
            {
                if (v <= 0) continue;
                x = new Inim { Nome = n, Vaga = vaga, Ger = x == null ? 0 : x.Ger + 1, Vida = c, Ult = v }; inims[vaga] = x; mudou = true;
                AnotaB(now, "inimigo vaga " + vaga + " " + n + " vida=" + Nu(v) + " vez=" + x.Ger); continue;
            }
            if (v < x.Ult - 0.01f) { if (bNosso) x.Emp += x.Ult - v; else x.Meu += x.Ult - v; GolpesDaqui++; mudou = true; quieto = 0; caiuDele = false; }
            else if (v > x.Ult + 0.01f) AnotaB(now, n + " recuperou vida: " + Nu(x.Ult) + ">" + Nu(v));
            x.Ult = v;
        }
        return mudou;
    }
    void CuidaVida(long now)
    {
        if (!batDentro)
        {
            Metade(now, 0, 0);
            // O ultimo golpe pode ter sido o do fim: repete por 5 s.
            if (vMinha != 0) { vMinha = 0; vFim = now; if (vDele != 0) usados.Add(vDele); vDele = 0; }
            if (vPac != null && now - vFim < 5000) { if (now - vEnvio >= 200) { vEnvio = now; udpSend.Send(vPac, vPac.Length); } } else vPac = null;
            return;
        }
        if (vMinha != batNum) { if (vDele != 0) usados.Add(vDele); vMinha = batNum; vDele = 0; inims.Clear(); vPac = null; danoDele = null; quieto = 0; caiuDele = false; fimTent = 0; alis = new Ali[2]; aliDele = null; netVisto = new float[2]; caiuAli = false; aAviso = false; aMuda = now; }
        long p = Palco(); if (p == 0 || !VidaOn || batCod == 0) return;
        if (VeVida(now) || now - vEnvio >= 200) { if (inims.Count > 0) { vEnvio = now; vPac = PacoteVida(); udpSend.Send(vPac, vPac.Length); } }
        if (AliadoOn) VeAliados(now, ReadU32(p + 0x20));
        AvisoB d = batDele; DanoDele k = danoDele;
        if (k == null || k.Cod != batCod || usados.Contains(k.Num)) return;
        if (vDele == 0)
        {
            if (d == null || d.Estado != 1 || d.Num != k.Num || d.Cod != batCod || now - d.Ms > 1500) return;
            vDele = k.Num; AnotaB(now, "parceiro na mesma luta: vida dos inimigos igual"); lock (Avisos) Avisos.Enqueue("Vida dos inimigos igual nos dois PCs.");
        }
        if (k.Num != vDele) return;
        // v1.6.44: o Butters daqui ainda vai dar este golpe: espera ele.
        bool segura = SeguraGolpe(now);
        // So com a luta parada: fase 10, ninguem atacando, jogo rodando.
        uint gira = ReadU32(hdrQ + 12); bool roda = gira != vGira; vGira = gira;
        if (!roda || !QuebraOn || ReadU32(hdrQ + 8) != 1 || ReadU32(p + 0x20) != 10 || ReadU32(p + 0x128) != 0xFFFFFFFF) { quieto = 0; return; }
        if (quieto == 0) quieto = now;
        // O Kid so pode cair fora da vez dele, e ela volta rapido.
        if (now - quieto < QUIETO) { if (now - quieto >= 200 && alis[0] != null && ReadU32(p + 0x280) != alis[0].Id) CuidaAliados(now, p, segura); return; }
        bool perdeu = caiuAli && alis[0] != null && alis[1] != null && alis[0].Ult <= 0 && alis[1].Ult <= 0;
        if ((perdeu || (caiuDele && !segura)) && FimOn && fimTent < 5)
        {
            bool vivo = false; foreach (Inim x in inims.Values) if (x.Ult > 0) vivo = true;
            if (!vivo || perdeu)
            {
                // Espera o inimigo terminar de cair.
                if (now - quieto < CAINDO) return;
                fimTent++; quieto = 0; WriteU32(hdrQ + 16, (uint)p); WriteU32(hdrQ + 0xB4, 0xFFFFFFFF); int g = MandaB(12, 1000);
                uint r = ReadU32(hdrQ + 0xB4); AnotaB(now, "todos cairam, pedi pro jogo conferir o fim: resposta=" + g + " acabou=" + (int)r + " fase=" + ReadU32(p + 0x20));
                if (g == 3 && r == 1) { FinsPedidos++; caiuDele = false; caiuAli = false; }
                return;
            }
        }
        for (int i = 0; i < BitConverter.ToInt32(k.B, 12) && !segura; i++)
        {
            int o = 16 + 16 * i; Inim x; if (!inims.TryGetValue(BitConverter.ToUInt32(k.B, o), out x)) continue;
            float total = BitConverter.ToSingle(k.B, o + 12), falta = total - x.Apl;
            if (x.Ger != BitConverter.ToUInt32(k.B, o + 4) || SomaNome(x.Nome) != BitConverter.ToUInt32(k.B, o + 8) || float.IsNaN(total) || x.Ult <= 0 || falta < 0.9f || now < x.Espera) continue;
            if (total != x.Visto) { x.Visto = total; x.VistoMs = now; }
            if (EsperaVez(now, x.VistoMs)) continue;
            float dano = falta >= x.Ult ? (float)Math.Ceiling(x.Ult) : (float)Math.Round(falta);
            WriteRaw(hdrQ + 0x40, GolpeVida(dano)); WriteU32(hdrQ + 16, (uint)x.Vida); WriteU32(hdrQ + 20, 0xFFFFFFFF); WriteU32(hdrQ + 24, 0xFFFFFFFF);
            WriteU32(hdrQ + 0xB8, (uint)p); WriteU32(hdrQ + 0xB0, 0xFFFFFFFF); WriteU32(hdrQ + 0xB4, 0xFFFFFFFF);
            int g = MandaB(11, 1000); quieto = 0;
            // Sem resposta a tempo: o jogo pode ter feito na ultima hora.
            if (g != 3 && g != 4) Thread.Sleep(60);
            if (ReadU32(hdrQ + 0xB4) == 0xFFFFFFFF) { x.Espera = now + 500; if (g != 4) AnotaB(now, "golpe do parceiro sem resposta em " + x.Nome); return; }
            float antes = ReadF(hdrQ + 0xB0), depois = ReadF(hdrQ + 0xB4);
            if (antes < x.Ult - 0.01f) { x.Meu += x.Ult - antes; GolpesDaqui++; }
            x.Ult = depois;
            if (antes - depois > 0.01f) { x.Apl += antes - depois; x.Tent = 0; GolpesDele++; caiuDele = depois <= 0; AnotaB(now, "golpe do parceiro em " + x.Nome + " (vaga " + x.Vaga + "): " + Nu(antes) + ">" + Nu(depois) + (depois <= 0 ? " CAIU" : "")); }
            else { x.Tent++; x.Espera = now + 3000; if (x.Tent >= 4) { x.Apl = total; x.Tent = 0; GolpesRuins++; AnotaB(now, "o jogo nao aceitou o golpe do parceiro em " + x.Nome + ", vida=" + Nu(depois)); } }
            return;
        }
        CuidaAliados(now, p, segura);
    }

    // ===== TURNOS (v1.6.44) =====
    // Cada um joga com o seu Kid. Na vez do Butters, o jogo daqui espera o
    // parceiro acabar a vez do Kid dele, e o Butters da o ataque normal dele
    // no mesmo inimigo, pelo menu do proprio jogo (kit vez-butters).
    // Dano: o golpe do Butters e "emprestado" (Emp). No fim da vez ele e
    // descontado do dano que o parceiro ja mandou, entao nao conta duas
    // vezes. Se passou, a sobra vai pro parceiro: a vida fica igual.
    // Pacote SPT1 (32 bytes): +4 codigo, +8 numero da batalha, +12 vezes do
    // Kid acabadas, +16 tipo da ultima (1 atacou, 2 nao), +20 vaga do alvo,
    // +24 1 = o Kid esta atacando agora.
    class TurnoB { public uint Num, Cod, Vez, Tipo, Alvo, Ataca; public long Ms; }
    public static uint PORTA_ORD = 0x737B10, POE_ALVO = 0x8217F0;
    const uint MARTELO = 0xB5223B9E, CORPO = 0xB3019A46, NADA = 0xFFFFFFFF;
    public static uint CLIQUE = 0x830950; static readonly byte[] ORIG_O = { 0x55, 0x8B, 0xEC, 0x83, 0xEC, 0x08 };
    public volatile bool TurnoOn = false, ForteOn = false; bool desvioO = false; int bForte = 0;
    public volatile int FortesCertos = 0, FortesErrados = 0;
    public volatile int TurnosFeitos = 0, TurnosMao = 0, TurnosFalhas = 0;
    volatile TurnoB turnoDele = null;
    uint tNum = 0, tVez = 0, tTipo = 0, tAlvo = 0, tFeita = 0, tPos = 0, tGira = 0, bVez = 0, bAlvo = 0, tMandou = 0; int tQuem = 0, bPasso = 0, bAviso = 0;
    bool tAtk = false, tKid = true, bNosso = false; long bMs = 0, bPr = 0, tEnvio = -10000, tAntes = 0;
    HashSet<uint> bJa = new HashSet<uint>(); Dictionary<Inim, float> tMeu = new Dictionary<Inim, float>();
    static byte[] OrdemB(uint n, uint a, uint b, uint id, uint ser)
    {
        byte[] o = new byte[0x8C]; for (int i = 0x48; i < 0x88; i++) o[i] = 0xFF;
        Array.Copy(BitConverter.GetBytes(n), 0, o, 0, 4); Array.Copy(BitConverter.GetBytes(a), 0, o, 4, 4); Array.Copy(BitConverter.GetBytes(b), 0, o, 8, 4);
        Array.Copy(BitConverter.GetBytes(id), 0, o, 0x48, 4); Array.Copy(BitConverter.GetBytes(ser), 0, o, 0x4C, 4); return o;
    }
    // Ficha de quem esta na vaga (0 Kid, 1 Butters, 4 a 12 inimigos).
    long FichaB(uint vaga)
    {
        uint q = Math.Min(ReadU32(LISTAS + 0x43 * 20), 40);
        for (uint i = 0; i < q; i++) { long o = ItemL(0x43, i); if (o == 0 || ReadU32(o + 0x10) != 4 || ReadU32(o + 0x34) != vaga) continue; long r = ReadU32(o + 0x0C); if (r != 0 && ReadU32(r) == 0xBFB3C4) return r; }
        return 0;
    }
    uint VagaDe(uint id, uint ser) { if (id != NADA) for (uint v = 4; v <= 12; v++) { long r = FichaB(v); if (r != 0 && ReadU32(r + 0x68) == id && ReadU32(r + 0x6C) == ser) return v; } return 0; }
    bool RecebeTurno(byte[] b)
    {
        if (b.Length < 4 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x54 || b[3] != 0x31) return false;
        if (b.Length != 32) return true;
        turnoDele = new TurnoB { Cod = BitConverter.ToUInt32(b, 4), Num = BitConverter.ToUInt32(b, 8), Vez = BitConverter.ToUInt32(b, 12), Tipo = BitConverter.ToUInt32(b, 16), Alvo = BitConverter.ToUInt32(b, 20), Ataca = BitConverter.ToUInt32(b, 24), Ms = clock.ElapsedMilliseconds };
        return true;
    }
    TurnoB ParceiroT(long now) { TurnoB t = turnoDele; return TurnoOn && t != null && vDele != 0 && t.Num == vDele && t.Cod == batCod && now - t.Ms < 3000 ? t : null; }
    // Butters esperando a vez do parceiro: o dano pode chegar antes do aviso
    // da vez (pacote perdido). Fica guardado, senao o Butters bateria a mais.
    // v1.6.50: so ate chegar um aviso mais novo que o dano. Sangramento nao e
    // golpe do Kid do parceiro: entra em 1 s, nao espera a proxima vez dele.
    bool EsperaVez(long now, long visto) { TurnoB t = ParceiroT(now); return tQuem == 2 && bPasso == 0 && t != null && (now - visto < 1000 || t.Ms < visto + 800); }
    bool SeguraGolpe(long now)
    {
        TurnoB t = ParceiroT(now); if (t == null || !(t.Ataca == 1 || (t.Vez != tFeita && t.Tipo == 1))) return false;
        long r = FichaB(1), c = r == 0 ? 0 : CompB(r, 19); return c != 0 && ReadF(c + 0x18) > 0;
    }
    int MandaT(long p, long r, uint n, uint a, uint b, uint alvo)
    {
        long c = CompB(r, 0x26), m = alvo == 0 ? 0 : CompB(r, 0x28), e = alvo == 0 ? 0 : FichaB(alvo); if (c == 0 || (alvo != 0 && (m == 0 || e == 0))) return 4;
        WriteRaw(hdrQ + 0x100, OrdemB(n, a, b, n == 0x3ED ? ReadU32(r + 0x68) : NADA, n == 0x3ED ? ReadU32(r + 0x6C) : NADA));
        WriteU32(hdrQ + 0x10, (uint)c); WriteU32(hdrQ + 0x14, (uint)m); if (e != 0) { WriteU32(hdrQ + 0x24, ReadU32(e + 0x68)); WriteU32(hdrQ + 0x28, ReadU32(e + 0x6C)); }
        WriteU32(hdrQ + 0xB8, (uint)p); return MandaB(13, 1000);
    }
    uint AlvoVivo(uint quer) { Inim x; if (!bJa.Contains(quer) && inims.TryGetValue(quer, out x) && x.Ult > 0) return quer; for (uint v = 4; v <= 12; v++) if (!bJa.Contains(v) && inims.TryGetValue(v, out x) && x.Ult > 0) return v; return 0; }
    void AvisaT(long now, int qual, string s) { if (bAviso == qual) return; bAviso = qual; AnotaB(now, "vez do Butters: " + s); lock (Avisos) Avisos.Enqueue("Vez do Butters: " + s); if (qual > 1) ThreadPool.QueueUserWorkItem(delegate { try { Console.Beep(700, 150); Console.Beep(700, 150); } catch { } }); }
    // v1.6.45: o golpe forte tira uns 42. So vale a pena se o do parceiro tirou
    // isso ou se ja derruba o inimigo: senao o Butters tiraria vida a mais.
    void ArmaForte(long now, long rb, uint vaga)
    {
        Inim x; bForte = 0; if (!ForteOn || !inims.TryGetValue(vaga, out x)) return;
        float falta = FaltaDele(x); long c = CompB(rb, 0x26);
        if (c == 0 || (falta < 40 && falta < x.Ult)) { AnotaB(now, "golpe normal: o do parceiro tirou " + Nu(falta)); return; }
        WriteRaw(hdrQ + 0x200, new byte[0xA0]); WriteU32(hdrQ + 0x204, (uint)c); WriteU32(hdrQ + 0x200, 1); bForte = 1; AnotaB(now, "golpe forte armado: o do parceiro tirou " + Nu(falta));
    }
    void SoltaForte(long now)
    {
        if (bForte == 0) return; bForte = 0;
        byte[] b = ReadRaw(hdrQ + 0x200, 0x20); if (b == null) return; uint passo = BitConverter.ToUInt32(b, 0), saiu = BitConverter.ToUInt32(b, 0x14);
        WriteU32(hdrQ + 0x200, passo == 3 ? 5u : 0u); if (saiu == 0x3F) FortesCertos++; else FortesErrados++;
        AnotaB(now, "golpe forte: " + (saiu == 0x3F ? "SAIU" : saiu == 0x40 ? "saiu o normal" : "nao saiu") + " passo=" + passo + " quadros=" + BitConverter.ToUInt32(b, 0x0C) + " clique=" + BitConverter.ToUInt32(b, 0x10) + " espera=" + (passo < 3 ? 0 : (int)(BitConverter.ToUInt32(b, 0x1C) - BitConverter.ToUInt32(b, 0x18))));
    }
    float FaltaDele(Inim x)
    {
        DanoDele k = danoDele; float falta = 0;
        if (k != null && k.Num == vDele && vDele != 0) for (int i = 0; i < BitConverter.ToInt32(k.B, 12); i++) { int o = 16 + 16 * i; if (BitConverter.ToUInt32(k.B, o) == x.Vaga && BitConverter.ToUInt32(k.B, o + 4) == x.Ger && BitConverter.ToUInt32(k.B, o + 8) == SomaNome(x.Nome)) falta = Math.Max(0, BitConverter.ToSingle(k.B, o + 12) - x.Apl); }
        return falta;
    }
    // O golpe do Butters vale como o do parceiro; so a sobra conta como nossa.
    void AcertaEmp(long now)
    {
        foreach (Inim x in inims.Values)
        {
            if (x.Emp <= 0.01f) continue; float falta = FaltaDele(x);
            float vale = Math.Min(x.Emp, falta); x.Apl += vale; x.Meu += x.Emp - vale;
            AnotaB(now, "Butters tirou " + Nu(x.Emp) + " de " + x.Nome + " (vaga " + x.Vaga + "): " + Nu(vale) + " do golpe do parceiro, sobra " + Nu(x.Emp - vale) + ", falta " + Nu(falta - vale)); x.Emp = 0;
        }
    }
    // v1.6.51: ninguem joga com o Butters sem querer. Vale enquanto ele espera
    // o parceiro ou copia; solta se for pra jogar na mao ou se o parceiro cair.
    uint travaB = 0, cliquesB = 0; public volatile int CliquesTravados = 0;
    void TravaB(long now, bool quer)
    {
        if (!ForteOn || hdrQ == 0) return; uint c = 0;
        if (quer) { long r = FichaB(1); c = r == 0 ? 0 : (uint)CompB(r, 0x26); }
        if (c != travaB) { travaB = c; WriteU32(hdrQ + 0x2D0, c); }
        uint n = ReadU32(hdrQ + 0x2D4); if (n == cliquesB) return;
        bool primeiro = cliquesB == 0; cliquesB = n; CliquesTravados = (int)n; AnotaB(now, "clique no Butters travado, total=" + n);
        if (primeiro) lock (Avisos) Avisos.Enqueue("O Butters joga sozinho: ele copia o seu parceiro. Espere a vez dele.");
    }
    void MaoB(long now, string s) { AnotaB(now, "vez do Butters: " + s); TurnosMao++; TurnoB t = ParceiroT(now); if (t != null) tFeita = t.Vez; bNosso = false; bPasso = 8; }
    void CuidaTurno(long now)
    {
        OrdemVez(now);
        if (!batDentro) { TravaB(now, false); SoltaForte(now); tNum = 0; bNosso = false; return; }
        if (!TurnoOn || batCod == 0) return;
        if (tNum != batNum) { tNum = batNum; tVez = tTipo = tAlvo = tFeita = tPos = 0; tQuem = bPasso = bAviso = 0; tAtk = bNosso = false; tKid = !SouHost; bJa.Clear(); tMeu.Clear(); turnoDele = null; tEnvio = -10000; tMandou = 0; }
        long p = Palco(); if (p == 0) return;
        uint fase = ReadU32(p + 0x20), id = ReadU32(p + 0x280), se = ReadU32(p + 0x284), at = ReadU32(p + 0x128), atS = ReadU32(p + 0x12C);
        int quem = fase != 10 || id == NADA ? 3 : id == ReadU32(p + 0xF0) && se == ReadU32(p + 0xF4) ? 1 : id == ReadU32(p + 0xF8) && se == ReadU32(p + 0xFC) ? 2 : 3;
        if (quem != tQuem)
        {
            // v1.6.50: fase 13 = este golpe ganhou a luta. Avisa a vez tambem,
            // senao o Butters do parceiro ficava esperando ate perder o sinal.
            if (tQuem == 1 && (fase == 10 || (fase == 13 && tAtk)))
            {
                // Alvo = quem mais perdeu vida nesta vez; se ninguem, a mira.
                float mais = 0.01f; uint alvo = tAtk ? tPos : 0;
                foreach (Inim x in inims.Values) { float era; tMeu.TryGetValue(x, out era); if (x.Meu - era > mais) { mais = x.Meu - era; alvo = x.Vaga; } }
                tVez++; tAlvo = alvo; tTipo = alvo == 0 ? 2u : 1u;
                AnotaB(now, "acabou a vez " + tVez + " do meu Kid: " + (alvo == 0 ? "nao atacou" : "atacou a vaga " + alvo + ", dano " + Nu(mais < 0.1f ? 0 : mais)));
            }
            if (tQuem == 2)
            {
                SoltaForte(now);
                if (bNosso) { AcertaEmp(now); tFeita = bVez; }
                AnotaB(now, "acabou a vez do Butters (" + (bNosso ? "copiou o parceiro" : bPasso == 8 ? "na mao" : "sem golpe") + ")"); bNosso = false;
            }
            if (quem == 1) { tKid = true; tMeu.Clear(); foreach (Inim x in inims.Values) tMeu[x] = x.Meu; }
            if (quem == 2)
            {
                // O Kid nao teve vez (caido ou tonto): o parceiro nao pode esperar por ele.
                if (!tKid) { tVez++; tTipo = 2; tAlvo = 0; AnotaB(now, "meu Kid ficou sem a vez " + tVez); }
                tKid = false; bPasso = bAviso = 0; bMs = now; bJa.Clear(); AnotaB(now, "comecou a vez do Butters");
            }
            tAtk = false; tPos = 0; tQuem = quem;
        }
        TravaB(now, quem == 2 && bPasso < 4 && (ParceiroT(now) != null || (ordAgora == 1 && now - bMs < 30000)));
        if (quem == 1 && at != NADA) { if (!tAtk) { tAtk = true; tPos = VagaDe(at, atS); } }
        uint resumo = tVez * 2 + (tAtk && quem == 1 ? 1u : 0u);
        if (resumo != tMandou || now - tEnvio >= 200)
        {
            tMandou = resumo; tEnvio = now; byte[] b = new byte[32]; b[0] = 0x53; b[1] = 0x50; b[2] = 0x54; b[3] = 0x31; uint[] v = { batCod, batNum, tVez, tTipo, tAlvo, resumo & 1 };
            for (int i = 0; i < 6; i++) Array.Copy(BitConverter.GetBytes(v[i]), 0, b, 4 + 4 * i, 4); udpSend.Send(b, b.Length);
        }
        // Jogo parado (janela sem foco): os tempos esperam junto.
        uint gira = ReadU32(hdrQ + 12); bool roda = gira != tGira; tGira = gira; long dt = now - tAntes; tAntes = now;
        if (!roda) { bMs += dt; bPr += dt; return; }
        if (quem != 2 || bPasso == 8 || !QuebraOn || ReadU32(hdrQ + 8) != 1) return;
        if (bPasso == 4) return;
        if (at != NADA)
        {
            if (bPasso == 3) { bPasso = 4; TurnosFeitos++; AnotaB(now, "Butters atacou sozinho: pedi a vaga " + bAlvo + ", foi na " + VagaDe(at, atS)); ArmaForte(now, FichaB(1), VagaDe(at, atS)); }
            else MaoB(now, "ataque feito na mao");
            return;
        }
        TurnoB d = ParceiroT(now); long rb = FichaB(1); if (rb == 0) return;
        if (bPasso == 9) return;
        if (bPasso == 0)
        {
            if (now - bMs < 1500) return;
            if (d == null && ordAgora == 1 && now - bMs < 30000) { AvisaT(now, 1, "esperando o host atacar."); return; }
            if (d == null) { AvisaT(now, 2, "sem o parceiro na luta. Jogue voce com ele."); return; }
            if (d.Vez == tFeita) { AvisaT(now, 1, "esperando o parceiro atacar."); return; }
            if (d.Tipo != 1) { tFeita = d.Vez; AvisaT(now, 3, "o parceiro nao atacou. Jogue voce com ele."); bPasso = 9; return; }
            bVez = d.Vez; bAlvo = AlvoVivo(d.Alvo); if (bAlvo == 0) { tFeita = d.Vez; bPasso = 9; return; }
            int g = MandaT(p, rb, 0x2B, 8, 0xFFFFFFF8, 0); AnotaB(now, "copiando a vez " + d.Vez + " do parceiro (vaga " + d.Alvo + "): alvo " + bAlvo + " abrir=" + g); if (g == 3) { bPasso = 1; bPr = now + 100; } else bMs = now - 1000; return;
        }
        if (now < bPr) return;
        if (bPasso == 1) { int g = MandaT(p, rb, 0x3ED, MARTELO, CORPO, 0); AnotaB(now, "ataque normal=" + g); if (g == 3) { bPasso = 2; bPr = now + 1000; } else bPr = now + 500; return; }
        if (bPasso == 2)
        {
            bNosso = true; int g = MandaT(p, rb, 0x2B, 8, 0xFFFFFFF8, bAlvo); AnotaB(now, "mira na vaga " + bAlvo + " e confirma=" + g);
            if (g == 3) { bPasso = 3; bPr = now + 3000; } else { bNosso = false; bPr = now + 500; } return;
        }
        if (bPasso == 3)
        {
            bNosso = false; bJa.Add(bAlvo); AnotaB(now, "o jogo nao aceitou a vaga " + bAlvo); bAlvo = AlvoVivo(bAlvo);
            if (bAlvo != 0) { bPasso = 2; bPr = now; } else { TurnosFalhas++; tFeita = bVez; bPasso = 9; AvisaT(now, 4, "nao consegui atacar. Jogue voce com ele."); }
        }
    }

    void QuebraLoop()
    {
        int areaObjs = 0; long lista = -10000, envio = -10000; string ultimo = "";
        Dictionary<string, int> tent = new Dictionary<string, int>();
        Dictionary<string, long> falhou = new Dictionary<string, long>();
        HashSet<string> esperando = new HashSet<string>();
        while (running)
        {
            try
            {
                Thread.Sleep(100);
                int area = MyAreaCode; long now = clock.ElapsedMilliseconds;
                VeBatalha(now); CuidaVida(now); CuidaTurno(now);
                if (batDentro) { SegueBatalha(now); continue; }
                if (!ChainValid || area <= 0) continue;
                SegueBatalha(now);
                if (area != areaObjs) { objs = new List<Obj>(); gars = new List<Gar>(); caixas = new List<Gar>(); portasXY = new List<float>(); fechei.Clear(); tent.Clear(); esperando.Clear(); }
                if (area != areaObjs || now - lista >= 1000) { ListaObjs(area, now); areaObjs = area; lista = now; }
                CuidaGaragens(area, now);
                CuidaMissao(now); CuidaVars(now); CuidaMae(area, now); CuidaRua(now); CuidaPasseio(now);
                List<string> quebrados = new List<string>();
                foreach (Obj o in objs)
                {
                    int e = EstadoObj(o.Vida);
                    if (e == 2)
                    {
                        quebrados.Add(o.Nome);
                        if (!o.Quebrado) { o.Quebrado = true; QuebraVistos++; Anota(now, "quebrou aqui: " + o.Nome); }
                    }
                    else if (e == 1 && o.Quebrado) { o.Quebrado = false; o.Desde = now; Anota(now, "voltou inteiro: " + o.Nome); }
                }
                string agora = area + ":" + string.Join("|", quebrados.ToArray());
                if (agora != ultimo || now - envio >= 1000)
                {
                    byte[] p = PacoteQuebra(area, quebrados);
                    udpSend.Send(p, p.Length); ultimo = agora; envio = now;
                }
                HashSet<string> quer;
                lock (pedidosLock) { quer = pedidosArea == area && now - pedidosMs < 3000 ? pedidos : null; }
                if (quer == null || !QuebraOn) continue;
                foreach (Obj o in objs)
                {
                    // 1,5 s inteiro na sala: nada de mexer durante a carga.
                    if (!quer.Contains(o.Nome) || now - o.Desde < 1500 || EstadoObj(o.Vida) != 1) continue;
                    int n; tent.TryGetValue(o.Nome, out n);
                    if (n >= 3)
                    {
                        // Falhou 3x com o jogo rodando: espera 10 s.
                        long f; falhou.TryGetValue(o.Nome, out f);
                        if (now - f < 10000) continue;
                        n = 0;
                    }
                    int c = PedeQuebra(o);
                    if (c == 0) break;
                    if (c == 5 && EstadoObj(o.Vida) == 1)
                    {
                        if (esperando.Add(o.Nome)) Anota(now, "jogo parado, vai tentar de novo: " + o.Nome);
                        break;
                    }
                    esperando.Remove(o.Nome); falhou[o.Nome] = now;
                    tent[o.Nome] = n + 1;
                    if (EstadoObj(o.Vida) == 2) { o.Quebrado = true; tent[o.Nome] = 0; QuebraFeitos++; }
                    else QuebraFalhas++;
                    Anota(now, "pedido do parceiro: " + o.Nome + " resposta=" + c + " estado=" + EstadoObj(o.Vida));
                    break;
                }
            }
            catch { Thread.Sleep(100); }
        }
    }

    public bool RemoveHook()
    {
        // A memoria do stub NAO e liberada de proposito:
        // nenhuma thread cai em endereco morto.
        if (!HookOn) return true;
        WriteRaw(hdr, BitConverter.GetBytes(0));
        bool ok = WriteRaw(WORKER, ORIG) && Same(ReadRaw(WORKER, 9), ORIG);
        FlushInstructionCache(handle, new IntPtr(WORKER), new IntPtr(9));
        if (ok) HookOn = false;
        return ok;
    }

    // ===== GRAVADOR DE GOLPES (v1.6.10), so leitura =====
    // Anota cada animacao que o Kid toca, com o estilo de
    // arma (+0x31C, nomes em 0xD7D868), pro arco e o peido.
    public List<string> Golpes = new List<string>();
    uint golpeSt = 0xFFFFFFFF, golpeAnt = 0, golpeEst = 0, golpeEst2 = 0;
    string NomeAnim(long tabela)
    {
        uint p = ReadU32(tabela);
        return p == 0 ? "-" : ReadName(p, 32);
    }
    void AnotaGolpe()
    {
        long n = node12Kid;
        if (n == 0 || Golpes.Count >= 5000) return;
        byte[] b = ReadRaw(n + 0x18, 12), e = ReadRaw(n + 0x314, 16);
        if (b == null || e == null) return;
        uint st = BitConverter.ToUInt32(b, 0), ant = BitConverter.ToUInt32(b, 8);
        uint es = BitConverter.ToUInt32(e, 8), es2 = BitConverter.ToUInt32(e, 12);
        if (st == golpeSt && ant == golpeAnt && es == golpeEst && es2 == golpeEst2) return;
        golpeSt = st; golpeAnt = ant; golpeEst = es; golpeEst2 = es2;
        Golpes.Add("t=" + clock.ElapsedMilliseconds + " novo=" + st + (st < 127 ? " " + NomeAnim(0xD7CC80 + (long)st * 24) : "") +
            " ant=" + ant + " +1C=" + BitConverter.ToUInt32(b, 4) + " dir=" + BitConverter.ToUInt32(e, 4) +
            " estilo=" + es + (es < 16 ? " " + NomeAnim(0xD7D868 + (long)es * 4) : "") +
            " estilo2=" + es2 + (es2 < 16 ? " " + NomeAnim(0xD7D868 + (long)es2 * 4) : ""));
    }

    [System.Runtime.InteropServices.DllImport("winmm.dll")]
    static extern int timeBeginPeriod(int ms);
    [System.Runtime.InteropServices.DllImport("winmm.dll")]
    static extern int timeEndPeriod(int ms);
    int seqEnviado = 0;
    // Lado real do parceiro (ja vinha no pacote pro ataque).
    int[] bufDir = new int[BUF_N];
    int aimDir = -1;

    void WatchKidAttack()
    {
        long n = node12Kid;
        if (n == 0) { kidPrev = 0; return; }
        uint st = ReadU32(n + 0x18);
        if (st == 93 && kidPrev != 93) OlhaPorta();
        // Arco na mao (+0x320 = 7): vai em pacote proprio (AvisaArco).
        if (st == 85 && kidPrev != 85 && kidPrev != 0 && ReadU32(n + 0x320) != 7) { atkSeq++; AtkSent++; }
        // v1.6.15: peido (89 = w_fart_gag). Vai em pacote proprio, 3x.
        if (st == 89 && kidPrev != 89 && kidPrev != 0) { peidoId++; peidoLado = (int)ReadU32(n + 0x318); peidoFalta = 3; peidoProx = 0; PeidoSent++; }
        long agora = clock.ElapsedMilliseconds;
        AvisaArco(n, st, agora);
        kidPrev = st;
        if (peidoFalta > 0 && agora >= peidoProx)
        {
            peidoFalta--; peidoProx = agora + 40;
            byte[] p = new byte[16]; p[0] = 0x53; p[1] = 0x50; p[2] = 0x46; p[3] = 0x31;
            Array.Copy(BitConverter.GetBytes(peidoId), 0, p, 4, 4); Array.Copy(BitConverter.GetBytes(peidoLado), 0, p, 8, 4); Array.Copy(BitConverter.GetBytes(MyAreaCode), 0, p, 12, 4);
            udpSend.Send(p, p.Length);
        }
    }

    // true = o ataque e dono da animacao do Butters.
    uint atkCham = 0;
    bool AttackTick(long now, bool podeArmar)
    {
        if (!HookOn) return false;
        long n = node12But;
        if (atkState == 0)
        {
            int dir = pendingDir, tiro = -1; uint cod = 85;
            if (dir >= 0) pendingDir = -1;
            else if (pendPeido >= 0) { dir = pendPeido; pendPeido = -1; cod = 92; tiro = -1; }
            else
            {
                tiro = pendTiro; if (tiro < 0) return false;
                // Espera o arco chegar na mao.
                if (now - tiroMs > 1500) { pendTiro = -1; ArcoFail++; return false; }
                if (!ArcoNaMao || now < arcoDesde) return false;
                pendTiro = -1; cod = 92; dir = tiro < 3 ? 0 : tiro < 6 ? 1 : tiro == 6 ? 2 : 3;
            }
            if (!podeArmar || n == 0) { if (tiro >= 0 && cod == 92) ArcoFail++; return false; }
            if (cod == 92 && !Empresta(dir, tiro)) { if (tiro >= 0) ArcoFail++; else PeidoFail++; return false; }
            atkTiro = cod == 92 && tiro >= 0;
            atkNode = n; atkCod = cod;
            WriteU32(hdr + 0x28, cod);
            WriteU32(hdr + 4, (uint)dir);
            WriteU32(hdr + 8, (uint)n);
            WriteU32(hdr, 1);
            if (ReadU32(n + 0x20) == cod) WriteU32(n + 0x20, 76);
            WriteU32(n + 0x318, (uint)dir);
            WriteU32(n + 0x18, cod);
            atkCham = hdrQ == 0 ? 0 : ReadU32(hdrQ + 12);
            atkState = 1; atkSince = now;
            return true;
        }
        // n == 0 e so o Resolve periodico no meio do caminho.
        if ((n != 0 && n != atkNode) || !ChainValid)
        {
            WriteU32(hdr, 0); atkState = 0; Devolve();
            return false;
        }
        n = atkNode;
        if (atkState == 1)
        {
            if (ReadU32(hdr) == 2) { atkState = 2; atkSince = now; if (atkCod == 85) AtkDone++; }
            else if (now - atkSince > 500)
            {
                if (Fontes.Count < 300) Fontes.Add("t=" + now + " golpe " + atkCod + " falhou: estado=" + ReadU32(n + 0x18) + " ant=" + ReadU32(n + 0x20) + " cmd=" + ReadU32(hdr) + " porta=" + Segura() + " existe=" + Existe() + " chamadas=" + (hdrQ == 0 ? 0 : ReadU32(hdrQ + 12) - atkCham));
                WriteU32(hdr, 0); WriteU32(n + 0x18, 76);
                atkState = 3; atkSince = now; Devolve(); if (atkCod == 85) AtkFail++; else if (atkTiro) ArcoFail++; else PeidoFail++;
            }
        }
        else if (atkState == 2)
        {
            // O clipe emprestado volta assim que o jogo o copiou.
            if (emprestado != null)
            {
                bool tocou = ReadName(n + 0x2B8, 32) == emprestado.Nome;
                if (tocou || now - atkSince >= 100) { Devolve(); if (atkTiro) { if (tocou) ArcoDone++; else ArcoFail++; } else if (tocou) PeidoDone++; else PeidoFail++; }
            }
            if (now - atkSince >= (atkCod == 85 ? 1000 : atkTiro ? 400 : 700))
            {
                WriteU32(hdr, 0); WriteU32(n + 0x18, 76);
                atkState = 3; atkSince = now;
            }
        }
        else if (now - atkSince >= 150) atkState = 0;
        return atkState != 0;
    }

    // ===== PEIDO DO FANTASMA (v1.6.15) =====
    // Testado no kit peido-butters2. O movimento mora num pacote que so
    // o Kid carrega; bind_swf (0x84A4B0) liga ele no Butters. No golpe, a
    // entrada "rir do peido" (92) aponta pro clipe do Kid por um instante.
    const long BIND = 0x84A4B0; const string PACOTE = "pc_1hs_special01";
    static readonly byte[] BIND_OK = { 0x55, 0x8B, 0xEC, 0x81, 0xEC, 0x70, 1, 0, 0 };
    static readonly string[] LADO = { "left", "right", "front", "back" };
    static readonly string[] RISO = { "fart_laugh_l", "fart_laugh_r", "fart_laugh", "fart_laugh_b" };
    class Troca { public string Nome; public int Dir; public long Rec, RecK, Ent, Pos, PosK; public uint Riso, Gag, CB, CK; }
    Troca[] trocas = null; Troca emprestado = null; object trocaLock = new object();
    uint atkCod = 85;
    int peidoId = Environment.TickCount & 0x3FFFFFFF, peidoLado = 0, peidoFalta = 0, ultPeido = 0; long peidoProx = 0;
    volatile int pendPeido = -1; Thread tPeido;
    public volatile bool PeidoPronto = false; public volatile string PeidoInfo = "esperando";
    public volatile int PeidoSent = 0, PeidoRecv = 0, PeidoDone = 0, PeidoFail = 0;

    // Codigo de texto do jogo (lookup3, semente 0x2A).
    static uint Rot(uint x, int k) { return (x << k) | (x >> (32 - k)); }
    static uint Pal(byte[] k, int o, int n) { uint v = 0; for (int i = 0; i < 4; i++) { v <<= 8; if (i < n) v |= k[o + i]; } return v; }
    public static uint Cod(string s)
    {
        byte[] k = System.Text.Encoding.ASCII.GetBytes(s.ToLowerInvariant()); int n = k.Length, o = 0; uint a, b, c;
        unchecked
        {
            a = b = c = 0xdeadbeef + (uint)n + 0x2a;
            while (n > 12)
            {
                a += Pal(k, o, 4); b += Pal(k, o + 4, 4); c += Pal(k, o + 8, 4);
                a -= c; a ^= Rot(c, 4); c += b; b -= a; b ^= Rot(a, 6); a += c; c -= b; c ^= Rot(b, 8); b += a;
                a -= c; a ^= Rot(c, 16); c += b; b -= a; b ^= Rot(a, 19); a += c; c -= b; c ^= Rot(b, 4); b += a; o += 12; n -= 12;
            }
            if (n == 0) return c;
            a += Pal(k, o, n); b += Pal(k, o + 4, n - 4); c += Pal(k, o + 8, n - 8);
            c ^= b; c -= Rot(b, 14); a ^= c; a -= Rot(c, 11); b ^= a; b -= Rot(a, 25); c ^= b; c -= Rot(b, 16);
            a ^= c; a -= Rot(c, 4); b ^= a; b -= Rot(a, 14); c ^= b; c -= Rot(b, 24); return c;
        }
    }
    long Comp(long rec, uint id)
    {
        long no = ReadU32(rec + 0x60);
        for (int i = 0; i < 128 && no != 0; i++) { if (ReadU32(no + 4) == id) return no; no = ReadU32(no + 0x14); }
        return 0;
    }
    bool TemPacote(long corpo) { return TemPacote(corpo, PACOTE); }
    bool TemPacote(long corpo, string nome)
    {
        long x = ReadU32(corpo + 0x148);
        for (int i = 0; i < 60 && x != 0; i++) { if (ReadName(x + 0x14, 32) == nome) return true; x = ReadU32(x + 0xB0); }
        return false;
    }
    // Entrada do banco de clipes: +0 clipe, +8 chave, +0xC proxima.
    long Entrada(long rec, uint c)
    {
        uint H = ReadU32((long)ReadU32(rec + 0x60) + 0x34), id = ReadU32(0x12FAF80 + (long)H * 0x1840 + 0xEC); if (id > 64) return 0;
        long bk = 0x1F47B64 + (long)id * 0x460; uint nb = ReadU32(bk + 4), t = ReadU32(bk); if (nb == 0 || nb > 5000 || t == 0) return 0;
        long no = ReadU32(t + 4L * (c % nb));
        for (int i = 0; i < 200 && no != 0; i++) { if (ReadU32(no + 8) == c) return no; no = ReadU32(no + 0xC); }
        return 0;
    }
    bool Carregado(uint c)
    {
        byte[] b = ReadRaw(0xCDB4FC, 4000);
        for (int i = 0; b != null && i < 1000; i++) { long x = BitConverter.ToUInt32(b, 4 * i); for (int k = 0; k < 40 && x > 0x100000; k++) { if (ReadU32(x + 4) == c) return true; x = ReadU32(x); } }
        return false;
    }
    // Lista de clipes do personagem: codigo -> posicao na lista.
    Dictionary<uint, long> Clipes(long rec)
    {
        Dictionary<uint, long> r = new Dictionary<uint, long>();
        long c = Comp(rec, 13); uint i = ReadU32(c + 0xE8); if (c == 0 || i >= 128 || ReadU32(0xCF18FC + 4L * i) != ReadU32(c + 0xE4)) return r;
        i = ReadU32(0xCF0D08 + 24L * i); return i >= 128 ? r : ListaDe(ReadU32(0xCF0D0C + 24L * i));
    }
    Dictionary<uint, long> ListaDe(long o)
    {
        Dictionary<uint, long> r = new Dictionary<uint, long>();
        long a = ReadU32(o + 0x48); uint q = ReadU32(o + 0x4C); if (o == 0 || a == 0 || q == 0 || q > 3000) return r;
        byte[] l = ReadRaw(a, (int)q * 4);
        for (int k = 0; l != null && k < q; k++)
        {
            byte[] x = ReadRaw(BitConverter.ToUInt32(l, 4 * k), 8);
            if (x != null && BitConverter.ToUInt32(x, 0) == 0xBE60B4) r[BitConverter.ToUInt32(x, 4)] = a + 4L * k;
        }
        return r;
    }
    Troca[] MontaTrocas(long rk, long rb)
    {
        Dictionary<uint, long> ck = Clipes(rk), cb = Clipes(rb); Troca[] r = new Troca[4];
        for (int i = 0; i < 4; i++)
        {
            Troca z = new Troca(); z.Dir = i; z.Rec = rb; z.RecK = rk; z.Nome = "fartgag_" + LADO[i]; z.Gag = Cod(z.Nome); z.Riso = Cod(RISO[i]);
            z.Ent = Entrada(rb, Cod("1hsw_fart_laugh" + LADO[i] + "1"));
            // Sobra de um kit fechado no X no meio do peido.
            if (z.Ent != 0 && ReadU32(z.Ent) == z.Gag) WriteU32(z.Ent, z.Riso);
            if (z.Ent == 0 || ReadU32(z.Ent) != z.Riso || !Carregado(z.Gag) || !ck.TryGetValue(z.Gag, out z.PosK) || !cb.TryGetValue(z.Riso, out z.Pos)) return null;
            z.CK = ReadU32(z.PosK); z.CB = ReadU32(z.Pos); r[i] = z;
        }
        return r;
    }
    bool Empresta(int dir, int tiro)
    {
        lock (trocaLock)
        {
            Troca[] l = tiro >= 0 ? tiros : trocas; int q = tiro >= 0 ? tiro : dir;
            if ((tiro < 0 && !PeidoPronto) || l == null || q < 0 || q >= l.Length) return false;
            Troca z = l[q];
            if (z.Rec != recBut || z.RecK != recKid || ReadU32(z.Ent) != z.Riso || ReadU32(z.Pos) != z.CB || ReadU32(z.PosK) != z.CK || ReadU32(z.CK) != 0xBE60B4 || ReadU32((long)z.CK + 4) != z.Gag) return false;
            emprestado = z;
            WriteU32(z.Pos, z.CK); WriteU32(z.Ent, z.Gag);
            return true;
        }
    }
    void Devolve()
    {
        lock (trocaLock)
        {
            Troca z = emprestado; if (z == null) return;
            if (ReadU32(z.Pos) == z.CK) WriteLivre(z.Pos, z.CB);
            if (ReadU32(z.Ent) == z.Gag) WriteLivre(z.Ent, z.Riso);
            emprestado = null;
        }
    }
    bool RecebePeido(byte[] b)
    {
        if (b.Length != 16 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x46 || b[3] != 0x31) return false;
        int id = BitConverter.ToInt32(b, 4), lado = BitConverter.ToInt32(b, 8);
        if (id == ultPeido) return true;
        ultPeido = id; PeidoRecv++;
        if (BitConverter.ToInt32(b, 12) == MyAreaCode) pendPeido = lado >= 0 && lado <= 3 ? lado : 2;
        return true;
    }
    // ===== ARCO DO FANTASMA (v1.6.16) =====
    // Testado no kit arco-butters2. Pecas do corpo: componente 0x39,
    // +0x1BC, tabela em +0x40, 16 bytes por encaixe, +0xC = codigo.
    // 27 = mao direita, 28 = mao esquerda, 38 = costas.
    const uint VAZIO = 0xDEADBF19;
    static readonly string[] TIRO = { "ranged_attackL", "ranged_attackLF", "ranged_attackLB", "ranged_attackR", "ranged_attackRF", "ranged_attackRB", "ranged_attackF1", "ranged_attackB1" };
    Troca[] tiros = null; bool atkTiro = false;
    volatile int pendTiro = -1; long tiroMs = 0, arcoDesde = 0;
    int arcoId = (Environment.TickCount & 0x3FFFFFFF) | 1, ultTiro = 0, arcoFalta = 0, arcoLado = 0, arcoVar = 0; long arcoProx = 0, tiroVisto = -1; bool maoAntes = false, tiroNoPacote = false;
    volatile string meuArco = ""; uint meu38 = 0, meu28 = 0;
    volatile string arcoParceiro = ""; long arcoVisto = -100000; volatile bool arcoMao = false;
    public volatile bool ArcoNaMao = false; string arcoTipo = "", n27 = "", n28 = ""; uint arcoRecusas = 0; long arcoCorpo = 0, arcoConta = -10000, arcoErro = -10000;
    public volatile string ArcoInfo = "esperando";
    public volatile int ArcoSent = 0, ArcoRecv = 0, ArcoDone = 0, ArcoFail = 0;

    // Mesma ordem do banco do jogo: variacao 1 = LF/RF, 2 = L/R, 3 = LB/RB.
    public static int QualTiro(int dir, int va)
    {
        if (dir == 2) return 6; if (dir == 3) return 7;
        return (dir == 1 ? 3 : 0) + (va == 1 ? 1 : va == 3 ? 2 : 0);
    }
    static bool NomeOk(string s)
    {
        if (s.Length == 0 || s.Length > 24) return false;
        foreach (char ch in s) if (!((ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_')) return false;
        return true;
    }
    // Roda na thread de envio. Pacote SPB1, 48 bytes: tiro (0 = so aviso),
    // lado, variacao, sala, arco na mao, tipo do arco.
    void AvisaArco(long n, uint st, long agora)
    {
        bool mao = ReadU32(n + 0x320) == 7 && st != 95;
        if (mao && st == 85 && kidPrev != 85 && kidPrev != 0) tiroVisto = agora;
        if (mao != maoAntes) { maoAntes = mao; arcoFalta = 3; arcoProx = 0; }
        // Espera o jogo escolher a variacao do tiro.
        if (tiroVisto >= 0 && (ReadU32(n + 0x20) == 85 || agora - tiroVisto > 60))
        {
            tiroVisto = -1; arcoId++; arcoLado = (int)ReadU32(n + 0x318); arcoVar = (int)ReadU32(n + 0x1C);
            tiroNoPacote = true; arcoFalta = 3; arcoProx = 0; ArcoSent++;
        }
        if (arcoFalta == 0 && mao && agora - arcoProx >= 400) arcoFalta = 1;
        if (arcoFalta <= 0 || agora < arcoProx) return;
        arcoFalta--; arcoProx = agora + 40;
        byte[] p = new byte[48]; p[0] = 0x53; p[1] = 0x50; p[2] = 0x42; p[3] = 0x31;
        Array.Copy(BitConverter.GetBytes(tiroNoPacote ? arcoId : 0), 0, p, 4, 4); Array.Copy(BitConverter.GetBytes(arcoLado), 0, p, 8, 4);
        Array.Copy(BitConverter.GetBytes(arcoVar), 0, p, 12, 4); Array.Copy(BitConverter.GetBytes(MyAreaCode), 0, p, 16, 4); p[20] = (byte)(mao ? 1 : 0);
        string tp = meuArco; if (NomeOk(tp)) System.Text.Encoding.ASCII.GetBytes(tp, 0, tp.Length, p, 24);
        udpSend.Send(p, p.Length);
        if (arcoFalta == 0) tiroNoPacote = false;
    }
    bool RecebeArco(byte[] b)
    {
        if (b.Length != 48 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x42 || b[3] != 0x31) return false;
        int id = BitConverter.ToInt32(b, 4), lado = BitConverter.ToInt32(b, 8), va = BitConverter.ToInt32(b, 12);
        bool aqui = BitConverter.ToInt32(b, 16) == MyAreaCode;
        string tp = System.Text.Encoding.ASCII.GetString(b, 24, 24).TrimEnd('\0'); if (NomeOk(tp)) arcoParceiro = tp;
        arcoMao = aqui && b[20] == 1; arcoVisto = clock.ElapsedMilliseconds;
        if (id == 0 || id == ultTiro) return true;
        ultTiro = id; ArcoRecv++;
        if (aqui) { tiroMs = clock.ElapsedMilliseconds; pendTiro = QualTiro(lado, va); }
        return true;
    }
    uint Peca(long corpo, int s) { long t = ReadU32(corpo + 0x1BC), e = t == 0 ? 0 : ReadU32(t + 0x40); return e == 0 ? 0 : ReadU32(e + 16L * s + 12); }
    // Nome pelo codigo: tabela 0xD3956C (codigo % 37), +4 codigo, +0x18 texto.
    string NomePeca(uint c)
    {
        if (c == 0 || c == VAZIO) return "";
        long x = ReadU32(0xD3956C + 4L * (c % 37));
        for (int k = 0; k < 2000 && x != 0; k++) { if (ReadU32(x + 4) == c) { string s = ReadName(x + 0x18, 48); return Cod(s) == c ? s : ""; } x = ReadU32(x); }
        return "";
    }
    static string Depois(string s, string ini) { return s.ToLowerInvariant().StartsWith(ini) ? s.Substring(ini.Length) : ""; }
    // Pede pro jogo rodar uma rotina no corpo do Butters. 3 = rodou.
    uint Pede(int rotina, uint encaixe, string nome, long n, long c)
    {
        if (!PodeEscrever()) return 0;
        WriteRaw(hdr + 0x40, System.Text.Encoding.ASCII.GetBytes(nome + "\0")); WriteU32(hdr + 0x2C, (uint)(stubAddr + rotina)); WriteU32(hdr + 0x30, encaixe);
        WriteU32(hdr + 0x24, (uint)n); WriteU32(hdr + 0x1C, (uint)c); WriteU32(hdr + 0x20, 0); WriteU32(hdr + 0x18, 1);
        uint k = 1;
        for (int i = 0; i < 60 && k != 3; i++)
        {
            // Sem troca de movimento o jogo nao passa no desvio: recarrega.
            uint e = ReadU32(n + 0x18);
            if (i % 20 == 3 && k == 1 && atkState == 0 && (e == 76 || e == 77 || e == 79) && n == node12But && ReadU32(n + 0x20) == e) WriteU32(n + 0x20, e == 76 ? 77u : 76u);
            Thread.Sleep(10); k = ReadU32(hdr + 0x18);
        }
        if (k != 2) WriteU32(hdr + 0x18, 0);
        return k;
    }
    // Troca o arco pela arma dele. So mexe no encaixe que ainda e do arco.
    bool TiraArco(long n, long c)
    {
        uint d = Cod("mstr_right_wpn_" + arcoTipo), e = Cod("mstr_left_wpn_" + arcoTipo);
        if (Peca(c, 27) == d) Pede(n27 == "" ? 0x280 : 0x240, 27, n27, n, c);
        if (Peca(c, 28) == e) Pede(n28 == "" ? 0x280 : 0x240, 28, n28, n, c);
        if (Peca(c, 27) == d || Peca(c, 28) == e) return false;
        ArcoNaMao = false; return true;
    }
    void ArcoTick(long now, long rb, long rk, long n)
    {
        // Tipo do meu arco: nas costas ou, com ele na mao, na esquerda.
        long ck = Comp(rk, 0x39);
        if (ck != 0 && ReadU32(ck) == 0xBDAAAC)
        {
            uint p38 = Peca(ck, 38), p28 = Peca(ck, 28);
            if (p38 != meu38 || p28 != meu28)
            {
                meu38 = p38; meu28 = p28; bool mao = ReadU32(node12Kid + 0x320) == 7;
                string s = mao ? Depois(NomePeca(p28), "mstr_left_wpn_") : Depois(NomePeca(p38), "mstr_backpack_");
                if (NomeOk(s)) meuArco = s;
            }
        }
        if (!ArcoNaMao || n == 0 || atkState != 0) return;
        bool quer = Writing && arcoMao && now - arcoVisto < 2000;
        if (quer || (Writing && pendTiro >= 0)) return;
        long c = Comp(rb, 0x39); if (c == 0 || ReadU32(c) != 0xBDAAAC || ReadU32(c + 0x80) == 0 || now - arcoErro < 500) return;
        if (!TiraArco(n, c)) arcoErro = now;
    }
    void PreparaArco(long now, long rb, long rk, long n, long c)
    {
        if (c != arcoCorpo) { arcoCorpo = c; arcoRecusas = 0; arcoConta = -10000; if (ArcoNaMao && Peca(c, 27) != Cod("mstr_right_wpn_" + arcoTipo)) ArcoNaMao = false; }
        bool quer = arcoMao && now - arcoVisto < 2000;
        if (atkState != 0 || now - arcoErro < 500) return;
        if (tiros == null || now - arcoConta > 2000)
        {
            // Pacote do meu arco; sem arco aqui, usa o do arco comum.
            string pac = ""; long x = ReadU32(Comp(rk, 0x39) + 0x148);
            for (int i = 0; i < 60 && x != 0; i++) { if (ReadName(x + 0x44, 8) == "bow") { pac = ReadName(x + 0x14, 32); break; } x = ReadU32(x + 0xB0); }
            if (pac == "") pac = "4thgrader_rangedtool_bow04";
            if (!TemPacote(c, pac))
            {
                tiros = null;
                if (arcoRecusas >= 3) { ArcoInfo = "o jogo recusou o pacote do arco"; return; }
                if (Pede(0x200, 0, pac, n, c) != 3) { ArcoInfo = "jogo parado, vai tentar de novo"; arcoErro = now; return; }
                if (ReadU32(hdr + 0x20) != 1 || !TemPacote(c, pac)) { arcoRecusas++; arcoErro = now; return; }
            }
            lock (trocaLock) { if (emprestado == null) { tiros = MontaTiros(rk, rb); arcoConta = now; } }
            ArcoInfo = tiros != null ? "pronto" : "clipe do arco nao carregado"; if (tiros == null) arcoErro = now;
        }
        if (!quer || ArcoNaMao || tiros == null) return;
        string tp = arcoParceiro != "" ? arcoParceiro : meuArco != "" ? meuArco : "toyBow"; string d = "mstr_right_wpn_" + tp, e = "mstr_left_wpn_" + tp;
        uint a = Peca(c, 27), b = Peca(c, 28); if (a == 0 || b == 0) return;
        n27 = NomePeca(a); n28 = NomePeca(b);
        if ((a != VAZIO && n27 == "") || (b != VAZIO && n28 == "")) { ArcoInfo = "arma do Butters sem nome"; arcoErro = now; return; }
        // Sobra de um kit fechado no X com o arco na mao.
        if (n27.ToLowerInvariant().Contains("bow")) n27 = "mstr_right_wpn_hammer";
        if (n28.ToLowerInvariant().Contains("bow")) n28 = "";
        arcoTipo = tp; ArcoNaMao = true; arcoDesde = long.MaxValue;
        uint r1 = Pede(0x240, 27, d, n, c), r2 = r1 == 3 ? Pede(0x240, 28, e, n, c) : 0;
        if (r1 != 3 || r2 != 3 || Peca(c, 27) != Cod(d)) { TiraArco(n, c); arcoErro = now; ArcoInfo = "jogo nao pos o arco, vai tentar de novo"; return; }
        ArcoInfo = "pronto"; arcoDesde = clock.ElapsedMilliseconds + 250;
    }
    // O jogo tem duas listas ranged_bow_tln.sdf, uma delas vazia.
    Troca[] MontaTiros(long rk, long rb)
    {
        Dictionary<uint, long> cb = Clipes(rb), la = null; Troca[] r = new Troca[8];
        for (int i = 0; i < 128 && la == null; i++) { long o = ReadU32(0xCF0D0C + 24L * i); if (o > 0x10000 && ReadName(o + 8, 32) == "ranged_bow_tln.sdf" && ReadU32(o + 0x4C) > 0) la = ListaDe(o); }
        for (int i = 0; i < 8 && la != null; i++)
        {
            int dir = i < 3 ? 0 : i < 6 ? 1 : i == 6 ? 2 : 3;
            Troca z = new Troca(); z.Nome = TIRO[i]; z.Dir = dir; z.Rec = rb; z.RecK = rk; z.Gag = Cod(z.Nome); z.Riso = Cod(RISO[dir]);
            z.Ent = Entrada(rb, Cod("1hsw_fart_laugh" + LADO[dir] + "1"));
            if (z.Ent != 0 && ReadU32(z.Ent) == z.Gag) WriteU32(z.Ent, z.Riso);
            if (z.Ent == 0 || ReadU32(z.Ent) != z.Riso || !Carregado(z.Gag) || !la.TryGetValue(z.Gag, out z.PosK) || !cb.TryGetValue(z.Riso, out z.Pos)) return null;
            z.CK = ReadU32(z.PosK); z.CB = ReadU32(z.Pos); r[i] = z;
        }
        return la == null ? null : r;
    }
    // Ao sair: devolve a arma com o jogo ainda desviado.
    void SoltaArco()
    {
        if (!ArcoNaMao || !HookOn || !ChainValid) return;
        long n = node12But, c = Comp(recBut, 0x39); if (n == 0 || c == 0 || ReadU32(c) != 0xBDAAAC) return;
        WriteU32(hdr, 0); atkState = 0; uint e = ReadU32(n + 0x18); if (e == 85 || e == 92) { WriteU32(n + 0x18, 76); Thread.Sleep(80); }
        for (int i = 0; i < 3 && !TiraArco(n, c); i++) { }
    }
    // Deixa o Butters pronto com antecedencia, em cada sala.
    void PeidoLoop()
    {
        long corpo = 0, desde = 0, conta = -10000; int recusas = 0, volta = 0;
        if (!Same(ReadRaw(POE, 8), POE_OK) || !Same(ReadRaw(TIRA, 4), TIRA_OK)) { PeidoInfo = ArcoInfo = "funcao do jogo diferente"; return; }
        if (!Same(ReadRaw(BIND, 9), BIND_OK)) { PeidoInfo = "funcao do jogo diferente"; return; }
        while (running)
        {
            try
            {
                Thread.Sleep(40);
                long now = clock.ElapsedMilliseconds, rb = recBut, rk = recKid, n = node12But;
                if (HookOn && ChainValid) ArcoTick(now, rb, rk, n);
                if (!HookOn || !ChainValid || !Writing || n == 0) { PeidoPronto = false; corpo = 0; continue; }
                long c = Comp(rb, 0x39);
                if (c != corpo) { corpo = c; desde = now; recusas = 0; conta = -10000; PeidoPronto = false; }
                if (c == 0 || ReadU32(c) != 0xBDAAAC || ReadU32(c + 0x80) == 0 || now - desde < 1500) continue;
                PreparaArco(now, rb, rk, n, c);
                if (++volta % 5 != 0) continue;
                if (!TemPacote(c))
                {
                    PeidoPronto = false;
                    if (recusas >= 3) { PeidoInfo = "o jogo recusou o pacote"; continue; }
                    if (Pede(0x200, 0, PACOTE, n, c) != 3) { PeidoInfo = "jogo parado, vai tentar de novo"; continue; }
                    if (ReadU32(hdr + 0x20) != 1 || !TemPacote(c)) { recusas++; continue; }
                    Thread.Sleep(500); conta = -10000;
                }
                if (now - conta < 2000 && PeidoPronto) continue;
                lock (trocaLock)
                {
                    if (emprestado != null) continue;
                    trocas = MontaTrocas(rk, rb); conta = now;
                    PeidoPronto = trocas != null; PeidoInfo = trocas != null ? "pronto" : "clipe do peido nao carregado";
                }
            }
            catch { Thread.Sleep(100); }
        }
    }

    // ===== PASSO DO FANTASMA (v1.6.7) =====
    uint passoCod = 0, passoDir = 0;
    long passoNo = 0, passoMs = 0, paradoDesde = 0;

    // Pede UMA carga de clipe: novo (+0x18) diferente
    // do anterior (+0x20) faz o jogo chamar o worker.
    void CarregaClipe(long n, uint cod, uint dir)
    {
        WriteU32(n + 0x314, dir);
        WriteU32(n + 0x318, dir);
        WriteU32(n + 0x20, cod == 76 ? 77u : 76u);
        WriteU32(n + 0x18, cod);
    }

    void Trava(long n, uint cod, uint dir)
    {
        if (!HookOn) return;
        WriteU32(hdr + 16, 0);
        if (cod == 0) return;
        WriteU32(hdr + 8, (uint)n);
        WriteU32(hdr + 20, dir);
        WriteU32(hdr + 16, cod);
    }

    void Andando(long n, uint cod, uint dir, long now)
    {
        paradoDesde = 0;
        bool mudou = n != passoNo || cod != passoCod || dir != passoDir;
        // Reforco caso algo troque o codigo sem chamar o worker.
        if (!mudou && now - passoMs >= 100 && ReadU32(n + 0x18) != cod) mudou = true;
        if (!mudou) return;
        Trava(n, cod, dir);
        CarregaClipe(n, cod, dir);
        passoNo = n; passoCod = cod; passoDir = dir; passoMs = now;
    }

    void Parou(long now, bool jaEsperou)
    {
        if (passoCod == 0) return;
        if (!jaEsperou)
        {
            if (paradoDesde == 0) paradoDesde = now;
            if (now - paradoDesde < 100) return;
        }
        Trava(passoNo, 0, 0);
        // So carrega o parado se o no ainda for o do Butters.
        if (ChainValid && passoNo == node12But) CarregaClipe(passoNo, 76, passoDir);
        passoCod = 0; paradoDesde = 0;
    }

    // Durante o ataque a animacao e dele.
    void SoltaPasso()
    {
        if (passoCod == 0) return;
        Trava(passoNo, 0, 0);
        passoCod = 0;
    }

    // ===== PAUSA DO SEGUIR (v1.6.9) =====
    // O objeto de movimento do Butters (vtable 0xB73748)
    // puxa ele de volta pro Kid local. Bit 2 em +0x350
    // pausa; o jogo apaga o bit a cada ~33 ms, entao a
    // thread religa na hora. So vale com o fantasma ativo.
    [System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
    struct MBI { public IntPtr Base, AllocBase; public uint AllocProtect; public IntPtr Size; public uint State, Protect, Type; }
    [System.Runtime.InteropServices.DllImport("kernel32.dll")]
    static extern IntPtr VirtualQueryEx(IntPtr h, IntPtr a, out MBI m, IntPtr n);
    const uint VT_MOVER = 0x00B73748, VT_DONO = 0x00B87374, VT_ANDA = 0x00B8760C;
    Thread tPausa;
    List<long> moverBlocos = new List<long>();
    long mover = 0;
    // Pede pro escritor parar um instante: com ele
    // escrevendo, a posicao do Butters nao e a do objeto.
    volatile bool cede = false, desconfia = false;
    public volatile bool PausaOn = false;
    public volatile int PausaReligou = 0, PausaAchou = 0, TrocaMs = 0;

    void MapeiaMovers()
    {
        List<long> l = new List<long>();
        long a = 0x10000; MBI m;
        IntPtr tamM = new IntPtr(System.Runtime.InteropServices.Marshal.SizeOf(typeof(MBI)));
        while (a < 0x7FFF0000L && VirtualQueryEx(handle, new IntPtr(a), out m, tamM) != IntPtr.Zero)
        {
            long ini = m.Base.ToInt64(), tam = m.Size.ToInt64();
            if (tam <= 0) break;
            if (m.State == 0x1000 && m.Protect == 0x04 && m.Type == 0x20000)
                for (long p = ini; p < ini + tam; p += 0x10000)
                {
                    int n = (int)Math.Min(0x10000, ini + tam - p);
                    byte[] b = ReadRaw(p, n);
                    if (b == null) continue;
                    for (int o = 0; o + 4 <= n; o += 4)
                        if (BitConverter.ToUInt32(b, o) == VT_MOVER) { l.Add(p); l.Add(n); break; }
                }
            a = ini + tam;
        }
        moverBlocos = l;
    }

    // Objeto com a posicao propria (+0x12C/+0x134) no
    // Butters e mais perto dele que do Kid. 0 = nenhum.
    // v1.6.18: colado no Kid (acontece ao trocar de sala), separa os
    // dois pela posicao exata: um objeto e o do Kid, o outro o do
    // Butters. So vale se der o mesmo 3 vezes seguidas.
    long duvida = 0, elemKid = 0; int duvidaN = 0; bool naTroca = false; string ultBusca = "";
    long AchaMover()
    {
        // Aceita 1 quadro de atraso, ate 1/3 da distancia entre os dois:
        // assim um nunca passa pelo outro.
        long doKid = 0, doBut = 0, ek = elemKid;
        double s = Math.Sqrt(Math.Pow(ReadF(elemBut + 0x0C) - ReadF(recKid + 0x10), 2) + Math.Pow(ReadF(elemBut + 0x2C) - ReadF(recKid + 0x18), 2));
        double folga = Math.Min(0.3, Math.Max(0.01, s / 3)), mk = folga, mb = folga; ultBusca = "";
        double bx = ReadF(elemBut + 0x0C), by = ReadF(elemBut + 0x2C);
        double kx = ReadF(recKid + 0x10), ky = ReadF(recKid + 0x18);
        long melhor = 0; double md = 0.6;
        for (int i = 0; i < moverBlocos.Count; i += 2)
        {
            byte[] b = ReadRaw(moverBlocos[i], (int)moverBlocos[i + 1]);
            if (b == null) continue;
            for (int o = 0; o + 4 <= b.Length; o += 4)
            {
                if (BitConverter.ToUInt32(b, o) != VT_MOVER) continue;
                double x = ReadF(moverBlocos[i] + o + 0x12C), y = ReadF(moverBlocos[i] + o + 0x134);
                double d = Math.Sqrt((x - bx) * (x - bx) + (y - by) * (y - by));
                double k = Math.Sqrt((x - kx) * (x - kx) + (y - ky) * (y - ky));
                // v1.6.19: andando, a posicao muda durante a busca. Le de
                // novo, juntinho, os que estao perto.
                if (naTroca && (d < 3 || k < 3))
                {
                    d = k = 1e9;
                    for (int v = 0; v < 3; v++)
                    {
                        bx = ReadF(elemBut + 0x0C); by = ReadF(elemBut + 0x2C); kx = ReadF(recKid + 0x10); ky = ReadF(recKid + 0x18);
                        x = ReadF(moverBlocos[i] + o + 0x12C); y = ReadF(moverBlocos[i] + o + 0x134);
                        d = Math.Min(d, Math.Sqrt((x - bx) * (x - bx) + (y - by) * (y - by)));
                        k = Math.Min(k, Math.Sqrt((x - kx) * (x - kx) + (y - ky) * (y - ky)));
                        if (ek != 0) { kx = ReadF(ek + 0x0C); ky = ReadF(ek + 0x2C); k = Math.Min(k, Math.Sqrt((x - kx) * (x - kx) + (y - ky) * (y - ky))); }
                    }
                    ultBusca += string.Format(System.Globalization.CultureInfo.InvariantCulture, " [{0:X} doButters={1:F3} doKid={2:F3}]", moverBlocos[i] + o, d, k);
                }
                if (d < md && d + 0.3 < k) { md = d; melhor = moverBlocos[i] + o; }
                if (d < mb) { mb = d; doBut = moverBlocos[i] + o; }
                if (k < mk) { mk = k; doKid = moverBlocos[i] + o; }
            }
        }
        // Na troca de sala, o objeto pode ter so o valor que o proprio
        // kit escreveu. Exige OUTRO objeto exatamente no Kid.
        if (melhor != 0 && !naTroca) { duvidaN = 0; return melhor; }
        if (melhor != 0) doBut = melhor;
        if ((melhor == 0 && s < 0.04) || doKid == 0 || doBut == 0 || doKid == doBut) { if (doBut != 0 && doKid == doBut) duvidaN = 0; return 0; }
        duvidaN = doBut == duvida ? duvidaN + 1 : 1; duvida = doBut;
        return duvidaN >= 3 ? doBut : 0;
    }

    bool BitPausa(long mv, bool liga)
    {
        if (mv == 0 || !PodeEscrever() || ReadU32(mv) != VT_MOVER) return false;
        byte[] b = ReadRaw(mv + 0x350, 1);
        if (b == null) return false;
        byte novo = (byte)(liga ? (b[0] | 2) : (b[0] & ~2));
        if (novo == b[0]) return false;
        b[0] = novo;
        return WriteRaw(mv + 0x350, b);
    }

    // v1.6.13: diz ao desvio qual objeto pausar.
    long marcado = 0;
    void MarcaMover(long m)
    {
        if (hdrQ == 0 || marcado == m) return;
        WriteU32(hdrQ + 0x1C, (uint)m); marcado = m;
    }
    public int AndaGravadas() { return hdrQ == 0 ? -1 : (int)ReadU32(hdrQ + 0x38); }
    public int PausaPerdida() { return hdrQ == 0 ? -1 : (int)ReadU32(hdrQ + 0x20); }

    void LargaMover(bool escreve)
    {
        MarcaMover(0);
        if (escreve && PausaOn) BitPausa(mover, false);
        PausaOn = false; mover = 0;
    }

    // Antes da sincronia, com o jogo no controle.
    public bool PreparaPausa()
    {
        MapeiaMovers();
        mover = AchaMover();
        if (mover != 0) PausaAchou++;
        return mover != 0;
    }

    void PausaLoop()
    {
        long recAntes = recBut, tentou = -10000, soltoAte = -1, mapeou = -10000; int voltas = 0; uint passos0 = 0;
        int areaAntes = MyAreaCode;
        float kxA = float.NaN, kyA = float.NaN;
        while (running)
        {
            try
            {
                long now = clock.ElapsedMilliseconds;
                // Trocou de sala (ou de Butters): o endereco pode
                // ser de outro personagem agora.
                float kx = ReadF(recKid + 0x10), ky = ReadF(recKid + 0x18);
                bool salto = Math.Abs(kx - kxA) + Math.Abs(ky - kyA) > 15.0f;
                kxA = kx; kyA = ky;
                int area = MyAreaCode;
                bool mudou = recBut != recAntes || salto || (area != 0 && areaAntes != 0 && area != areaAntes);
                if (desconfia) { desconfia = false; mudou = true; }
                recAntes = recBut; if (area != 0) areaAntes = area;
                // v1.6.18: na troca de sala o jogo leva o Butters ate o
                // kit achar o objeto certo (5 s no maximo). Escrever
                // antes disso fazia ele piscar entre dois lugares.
                if (mudou) { soltoAte = now + 5000; cede = true; voltas = 0; duvidaN = 0; passos0 = hdrQ == 0 ? 0 : ReadU32(hdrQ + 12); }
                if (mover != 0 && (mudou || !ChainValid || ReadU32(mover) != VT_MOVER)) { LargaMover(false); tentou = -10000; }

                if (mover == 0)
                {
                    if (now < soltoAte)
                    {
                        if (!ChainValid) { Thread.Sleep(20); continue; }
                        // Espera o jogo andar uns quadros sem o kit escrever.
                        if (now < soltoAte - 4850 || (QuebraOn && ReadU32(hdrQ + 12) - passos0 < 40)) { Thread.Sleep(20); continue; }
                        // Primeiro onde ja havia objetos; depois a memoria toda.
                        if (++voltas > 15 && now - mapeou > 1500) { MapeiaMovers(); mapeou = clock.ElapsedMilliseconds; }
                        long r = recBut; naTroca = true; long z = AchaMover(); naTroca = false;
                        if (z != 0 && r == recBut) { mover = z; PausaAchou++; BitPausa(z, true); PausaOn = true; MarcaMover(z); cede = false; TrocaMs = Math.Max(TrocaMs, (int)(clock.ElapsedMilliseconds - soltoAte + 5000)); }
                        Thread.Sleep(20);
                        continue;
                    }
                    bool vinha = cede; cede = false;
                    if (vinha && Fontes.Count < 200) Fontes.Add("t=" + now + " troca de sala sem achar o objeto em 5 s:" + ultBusca);
                    if (!ChainValid || now - tentou < 2000) { Thread.Sleep(20); continue; }
                    bool escrevia = Writing || vinha;
                    MapeiaMovers();
                    long a = 0;
                    if (escrevia) { cede = true; Thread.Sleep(80); }
                    for (int i = 0; i < 15 && a == 0 && running; i++) { a = AchaMover(); if (a == 0) Thread.Sleep(20); }
                    tentou = clock.ElapsedMilliseconds;
                    if (a != 0) { mover = a; PausaAchou++; if (escrevia) { BitPausa(a, true); PausaOn = true; } }
                    cede = false;
                    if (escrevia) Thread.Sleep(20);
                    continue;
                }
                if (!Writing)
                {
                    MarcaMover(0);
                    if (PausaOn) { BitPausa(mover, false); PausaOn = false; }
                    Thread.Sleep(5);
                    continue;
                }
                bool ja = PausaOn;
                PausaOn = true;
                MarcaMover(mover);
                if (Segura()) { Thread.Sleep(2); continue; }
                if (BitPausa(mover, true) && ja) PausaReligou++;
                Thread.Sleep(0);
            }
            catch { cede = false; Thread.Sleep(20); }
        }
        cede = false;
        LargaMover(true);
    }

    // ===== GRAVADOR DE PULOS (v1.6.8), so leitura =====
    public List<string> Pulos = new List<string>();
    public int PuloTotal = 0;
    float gravX, gravY;
    bool gravou = false;
    long ultimoPulo = 0;

    // Chamado ANTES de reescrever: se o Butters nao esta
    // onde o kit deixou, alguem do jogo mexeu nele.
    // v1.6.13: num pulo que fica parado no mesmo ponto, procura
    // quem no jogo guarda essa posicao. So leitura, ate 4 vezes.
    public volatile int OutraSala = 0;
    public List<string> Fontes = new List<string>();
    int buscas = 0; long ultimaBusca = -10000; volatile bool buscando = false;
    float fixoX = float.NaN, fixoY = float.NaN;
    void ProcuraFonte(long t, float x, float y)
    {
        List<string> l = new List<string>();
        long ini = clock.ElapsedMilliseconds, mv = mover, dono = mv == 0 ? 0 : ReadU32(mv + 0x2E8);
        long a = 0x10000; MBI m; uint bx = BitConverter.ToUInt32(BitConverter.GetBytes(x), 0), by = BitConverter.ToUInt32(BitConverter.GetBytes(y), 0);
        IntPtr tamM = new IntPtr(System.Runtime.InteropServices.Marshal.SizeOf(typeof(MBI)));
        int[] dy = { 4, 8, 0x10, 0x20 };
        while (running && a < 0x7FFF0000L && VirtualQueryEx(handle, new IntPtr(a), out m, tamM) != IntPtr.Zero)
        {
            long b0 = m.Base.ToInt64(), tam = m.Size.ToInt64();
            if (tam <= 0) break;
            if (m.State == 0x1000 && (m.Protect == 4 || m.Protect == 8 || m.Protect == 0x40))
                for (long p = b0; p < b0 + tam && running; p += 0x40000)
                {
                    int n = (int)Math.Min(0x40000 + 0x24, b0 + tam - p);
                    byte[] b = ReadRaw(p, n);
                    for (int o = 0; b != null && o + 8 <= n && o < 0x40000; o += 4)
                    {
                        if (b[o] != (byte)bx || BitConverter.ToUInt32(b, o) != bx) continue;
                        foreach (int q in dy)
                            if (o + q + 4 <= n && BitConverter.ToUInt32(b, o + q) == by && l.Count < 60)
                            {
                                long e = p + o; string onde = "";
                                if (mv != 0 && e >= mv && e < mv + 0x480) onde = "mover+" + (e - mv).ToString("X");
                                else if (dono != 0 && e >= dono && e < dono + 0x80) onde = "dono+" + (e - dono).ToString("X");
                                else if (e >= elemBut && e < elemBut + 0x1820) onde = "elem+" + (e - elemBut).ToString("X");
                                else if (e >= recBut && e < recBut + 0x80) onde = "rec+" + (e - recBut).ToString("X");
                                else for (int z = 4; z <= 0x600 && onde == ""; z += 4)
                                {
                                    uint v = ReadU32(e - z);
                                    if (v < 0xB3B000 || v >= 0xCA0000 || v % 4 != 0) continue;
                                    uint f = ReadU32(v), f2 = ReadU32(v + 4);
                                    if (f >= 0x401000 && f < 0xB3B000 && f2 >= 0x401000 && f2 < 0xB3B000) onde = "vt " + v.ToString("X") + " +" + z.ToString("X");
                                }
                                l.Add("  " + e.ToString("X") + " y+" + q.ToString("X") + " " + onde); break;
                            }
                    }
                }
            a = b0 + tam;
        }
        l.Insert(0, string.Format(System.Globalization.CultureInfo.InvariantCulture, "t={0} preso em ({1:F2},{2:F2}) busca={3}ms mover={4:X} dono={5:X} vt={6:X} sem pausa={7}", t, x, y, clock.ElapsedMilliseconds - ini, mv, dono, dono == 0 ? 0 : ReadU32(dono), PausaPerdida()));
        lock (Fontes) Fontes.AddRange(l);
        buscando = false;
    }

    void MedePulo(long now, float alvoX, float alvoY)
    {
        if (!gravou) return;
        float ex = ReadF(elemBut + 0x0C), ey = ReadF(elemBut + 0x2C);
        double d = Math.Sqrt((ex - gravX) * (ex - gravX) + (ey - gravY) * (ey - gravY));
        if (!(d > 0.15) || now - ultimoPulo < 50) return;
        ultimoPulo = now; PuloTotal++;
        if (d > 0.5 && ex == fixoX && ey == fixoY && !buscando && buscas < 4 && now - ultimaBusca > 8000)
        {
            buscas++; buscando = true; ultimaBusca = now;
            Thread tf = new Thread(delegate() { try { ProcuraFonte(now, ex, ey); } catch { buscando = false; } });
            tf.IsBackground = true; tf.Priority = ThreadPriority.BelowNormal; tf.Start();
        }
        fixoX = ex; fixoY = ey;
        if (Pulos.Count >= 3000) return;
        float kx = ReadF(recKid + 0x10), ky = ReadF(recKid + 0x18);
        double antes = Math.Sqrt((gravX - kx) * (gravX - kx) + (gravY - ky) * (gravY - ky));
        double depois = Math.Sqrt((ex - kx) * (ex - kx) + (ey - ky) * (ey - ky));
        long n = node12But, mv = mover;
        Pulos.Add(string.Format(System.Globalization.CultureInfo.InvariantCulture,
            "t={0} tam={1:F2} kit=({2:F2},{3:F2}) jogo=({4:F2},{5:F2}) kid=({6:F2},{7:F2}) distKid {8:F2}->{9:F2} alvo=({10:F2},{11:F2}) anim={12} pausa={13} religou={14} mover={15:X} pos=({16:F2},{17:F2}) estado={18} flags={19:X}",
            now, d, gravX, gravY, ex, ey, kx, ky, antes, depois, alvoX, alvoY, n == 0 ? 0 : ReadU32(n + 0x18),
            PausaOn ? 1 : 0, PausaReligou, mv, mv == 0 ? 0f : ReadF(mv + 0x12C), mv == 0 ? 0f : ReadF(mv + 0x134),
            mv == 0 ? 0 : ReadU32(mv + 0x2D0), mv == 0 ? 0 : ReadU32(mv + 0x350)));
    }

    uint ReadU32(long addr)
    {
        byte[] b = new byte[4];
        IntPtr r;
        if (!ReadProcessMemory(handle, new IntPtr(addr), b, 4, out r) || r.ToInt32() < 4) return 0;
        return BitConverter.ToUInt32(b, 0);
    }
    float ReadF(long addr)
    {
        byte[] b = new byte[4];
        IntPtr r;
        if (!ReadProcessMemory(handle, new IntPtr(addr), b, 4, out r) || r.ToInt32() < 4) return float.NaN;
        return BitConverter.ToSingle(b, 0);
    }
    // ===== TRAVA CONTRA CRASH (v1.6.19) =====
    // 23/12: ao entrar na casa, o jogo apagou o Butters da rua e o kit
    // seguiu escrevendo a posicao dele ali (2996.29 no dump). Agora toda
    // escrita confere antes, na tabela do jogo, se os dois existem.
    class Quem { public long Tab, SlotK, SlotB, RecK, RecB; public ulong IdK, IdB; }
    volatile Quem quem = null;
    readonly object quemLock = new object();
    long seguraAte = -1;
    public volatile int Barradas = 0, Seguradas = 0;
    bool NaTabela(long slot, long rec, ulong id)
    {
        byte[] b = ReadRaw(slot, 16);
        return b != null && BitConverter.ToUInt32(b, 0) == (uint)rec && BitConverter.ToUInt64(b, 8) == id && ReadU32(rec) == 0xBFB3C4;
    }
    bool Existe()
    {
        Quem q = quem;
        if (q == null) return true;
        if (ReadU32(0x1F74CA8) == (uint)q.Tab && NaTabela(q.SlotB, q.RecB, q.IdB) && NaTabela(q.SlotK, q.RecK, q.IdK)) return true;
        if (quem == q) ChainValid = false;
        return false;
    }
    bool Segura() { return clock.ElapsedMilliseconds < System.Threading.Interlocked.Read(ref seguraAte); }
    bool PodeEscrever() { if (!Segura() && Existe()) return true; Barradas++; return false; }
    bool Nosso(long a)
    {
        return (hdr != 0 && a >= hdr && a < hdr + 0x1000) || (hdrQ != 0 && a >= hdrQ && a < hdrQ + 0x1000);
    }
    // Usou uma porta: a sala e apagada ~1,2 s depois. Para antes.
    List<float> portasXY = new List<float>();
    void OlhaPorta()
    {
        float x = ReadF(recKid + 0x10), y = ReadF(recKid + 0x18); List<float> p = portasXY;
        for (int i = 0; i + 1 < p.Count; i += 2)
            if (Math.Abs(p[i] - x) + Math.Abs(p[i + 1] - y) < 6f)
            {
                System.Threading.Interlocked.Exchange(ref seguraAte, clock.ElapsedMilliseconds + 2500); Seguradas++; return;
            }
    }
    // So para enderecos em que o valor antigo foi conferido antes.
    void WriteLivre(long addr, uint v) { WriteRaw(addr, BitConverter.GetBytes(v)); }

    void WriteF(long addr, float v)
    {
        if (!Nosso(addr) && !PodeEscrever()) return;
        byte[] b = BitConverter.GetBytes(v);
        IntPtr w;
        WriteProcessMemory(handle, new IntPtr(addr), b, 4, out w);
    }
    void WriteU32(long addr, uint v)
    {
        if (!Nosso(addr) && !PodeEscrever()) return;
        byte[] b = BitConverter.GetBytes(v);
        IntPtr w;
        WriteProcessMemory(handle, new IntPtr(addr), b, 4, out w);
    }
    string ReadName(long addr, int max)
    {
        byte[] b = new byte[max];
        IntPtr r;
        if (!ReadProcessMemory(handle, new IntPtr(addr), b, max, out r)) return "";
        int n = r.ToInt32();
        System.Text.StringBuilder sb = new System.Text.StringBuilder();
        for (int i = 0; i < n; i++)
        {
            if (b[i] == 0) break;
            if (b[i] < 0x20 || b[i] > 0x7E) { sb.Append('?'); }
            else sb.Append((char)b[i]);
        }
        return sb.ToString();
    }

    string Canon(string raw)
    {
        int start = 0;
        while (start < raw.Length && raw[start] == '?') start++;
        int end = raw.Length;
        while (end > start && raw[end - 1] == '?') end--;
        if (end <= start) return "";
        return raw.Substring(start, end - start).Trim();
    }

    string ReadNameFrom(byte[] blk)
    {
        // Nome de um record ja lido num bloco: byte prefixo
        // em +0x2F, ASCII em +0x30. Mesma semantica do
        // ReadName/Canon: nao-imprimivel vira '?', para no
        // byte 0 e os '?' das pontas sao cortados no fim.
        // (Mesma leitura do CensoTabela, provado nos PCs.)
        System.Text.StringBuilder sb = new System.Text.StringBuilder();
        for (int i = 0x2F; i < blk.Length; i++)
        {
            byte c = blk[i];
            if (c == 0) break;
            if (c < 0x20 || c > 0x7E) { sb.Append('?'); }
            else sb.Append((char)c);
        }
        return Canon(sb.ToString());
    }

    int ParseAreaCode(string nome)
    {
        // Padrao ^[sc]_(\d{5})_ : devolve o codigo (ex.:
        // 10234) ou -1 se o nome nao casa.
        if (nome.Length < 9) return -1;
        char c0 = nome[0];
        if (c0 != 's' && c0 != 'c') return -1;
        if (nome[1] != '_') return -1;
        if (nome[7] != '_') return -1;
        int code = 0;
        for (int i = 2; i <= 6; i++)
        {
            char ch = nome[i];
            if (ch < '0' || ch > '9') return -1;
            code = code * 10 + (ch - '0');
        }
        return code;
    }

    int VoteInRadius(List<int> codes, List<float> xs, List<float> ys, float kx, float ky, double radius)
    {
        // Codigo mais votado entre os estaticos a ate
        // "radius" do Kid. Desempate deterministico: as
        // chaves sao percorridas em ordem crescente e so
        // um voto ESTRITAMENTE maior troca o campeao, ou
        // seja, em empate vence o MENOR codigo. Sem voto
        // no raio = 0.
        Dictionary<int, int> votes = new Dictionary<int, int>();
        for (int i = 0; i < codes.Count; i++)
        {
            double ddx = (double)xs[i] - (double)kx;
            double ddy = (double)ys[i] - (double)ky;
            double dist = Math.Sqrt(ddx * ddx + ddy * ddy);
            if (dist <= radius)
            {
                int c = codes[i];
                int v;
                if (votes.TryGetValue(c, out v)) votes[c] = v + 1;
                else votes[c] = 1;
            }
        }
        if (votes.Count == 0) return 0;
        List<int> keys = new List<int>(votes.Keys);
        keys.Sort();
        int bestCode = 0;
        int bestVotes = -1;
        for (int i = 0; i < keys.Count; i++)
        {
            int v = votes[keys[i]];
            if (v > bestVotes) { bestVotes = v; bestCode = keys[i]; }
        }
        return bestCode;
    }

    // ===== MESMA RUA EM LUGAR DIFERENTE (v1.6.31) =====
    // O jogo monta cada rua numa vaga da memoria (x perto de 0, 1000,
    // 2000 ou 3000), conforme o caminho feito. A mesma rua pode ficar
    // em x diferente nos dois PCs. Os dois trocam a posicao de objetos
    // fixos dela (pelo nome) e a diferenca converte a do parceiro.
    class Anc { public int Area; public Dictionary<uint, float[]> P; }
    volatile Anc ancMinhas = null, ancDele = null; readonly object ancLock = new object();
    volatile bool temAnc = false; volatile int desArea = 0; volatile float desX = 0, desY = 0;
    public volatile int VagasDif = 0;
    List<int> censoC; List<string> censoN; List<float> censoX, censoY;
    static uint HashNome(string s) { uint h = 2166136261; foreach (char c in s) h = unchecked((h ^ c) * 16777619); return h; }
    void MontaAncoras(int area)
    {
        Dictionary<uint, float[]> p = new Dictionary<uint, float[]>(); HashSet<uint> rep = new HashSet<uint>();
        if (area != 0 && censoC != null)
            for (int i = 0; i < censoC.Count; i++)
            {
                if (censoC[i] != area) continue;
                uint h = HashNome(censoN[i]);
                if (p.ContainsKey(h)) rep.Add(h); else p[h] = new float[] { censoX[i], censoY[i] };
            }
        foreach (uint h in rep) p.Remove(h);
        Anc a = new Anc(); a.Area = area; a.P = p; ancMinhas = a;
        CalculaDes();
    }
    // Tamanho 12 + 12*n: nunca 20 nem 28 (pacote de posicao).
    byte[] PacoteAncoras()
    {
        Anc a = ancMinhas; if (a == null || a.Area == 0) return null;
        List<uint> hs = new List<uint>(a.P.Keys); hs.Sort(); if (hs.Count > 40) hs.RemoveRange(40, hs.Count - 40);
        byte[] b = new byte[12 + 12 * hs.Count]; b[0] = 0x53; b[1] = 0x50; b[2] = 0x41; b[3] = 0x31;
        Array.Copy(BitConverter.GetBytes(a.Area), 0, b, 4, 4);
        for (int i = 0; i < hs.Count; i++)
        {
            float[] q = a.P[hs[i]];
            Array.Copy(BitConverter.GetBytes(hs[i]), 0, b, 12 + 12 * i, 4); Array.Copy(BitConverter.GetBytes(q[0]), 0, b, 16 + 12 * i, 4); Array.Copy(BitConverter.GetBytes(q[1]), 0, b, 20 + 12 * i, 4);
        }
        return b;
    }
    bool RecebeAncoras(byte[] b)
    {
        if (b.Length < 12 || b[0] != 0x53 || b[1] != 0x50 || b[2] != 0x41 || b[3] != 0x31) return false;
        Anc a = new Anc(); a.Area = BitConverter.ToInt32(b, 4); a.P = new Dictionary<uint, float[]>();
        for (int i = 12; i + 12 <= b.Length; i += 12) a.P[BitConverter.ToUInt32(b, i)] = new float[] { BitConverter.ToSingle(b, i + 4), BitConverter.ToSingle(b, i + 8) };
        ancDele = a; temAnc = true; CalculaDes();
        return true;
    }
    void CalculaDes()
    {
        lock (ancLock)
        {
            Anc a = ancMinhas, b = ancDele;
            if (a == null || b == null || a.Area == 0 || a.Area != b.Area) { desArea = 0; return; }
            List<float> dx = new List<float>(), dy = new List<float>(), ox, oy; float[] q;
            foreach (KeyValuePair<uint, float[]> k in b.P) if (a.P.TryGetValue(k.Key, out q)) { dx.Add(q[0] - k.Value[0]); dy.Add(q[1] - k.Value[1]); }
            float nx = 0, ny = 0;
            if (dx.Count > 0)
            {
                ox = new List<float>(dx); oy = new List<float>(dy); ox.Sort(); oy.Sort();
                float mx = ox[ox.Count / 2], my = oy[oy.Count / 2]; int certo = 0;
                for (int i = 0; i < dx.Count; i++) if (Math.Abs(dx[i] - mx) < 0.6f && Math.Abs(dy[i] - my) < 0.6f) certo++;
                // So converte se a maioria concorda.
                if (certo * 2 > dx.Count) { nx = Math.Abs(mx) < 0.05f ? 0 : mx; ny = Math.Abs(my) < 0.05f ? 0 : my; }
            }
            if (nx != 0 && (desArea != a.Area || Math.Abs(nx - desX) > 1f))
            {
                VagasDif++;
                if (Fontes.Count < 300) Fontes.Add(string.Format(System.Globalization.CultureInfo.InvariantCulture, "t={0} rua {1} em lugar diferente nos dois PCs: {2:F1};{3:F1} ({4} objetos)", clock.ElapsedMilliseconds, a.Area, nx, ny, dx.Count));
            }
            desX = nx; desY = ny; desArea = a.Area;
        }
    }

    int ComputeAreaCode()
    {
        // CODIGO da area (v1.6): lido da TABELA DE
        // ENTIDADES do motor ([0x1F74CA8], 1500 entradas
        // de 0x18, objeto em +0x00) - NAO mais do pool:
        // a densidade de records na janela do pool
        // variava por sessao e o hash antigo gerava
        // "area=DIFERENTE" falso com os dois PCs no
        // mesmo quarto. Aqui: acha o Kid ("_player_1")
        // na tabela e ve os records estaticos
        // (s_/c_NNNNN_) PERTO dele; o codigo mais votado
        // num raio de 200 e a area. Sem voto em 200,
        // tenta 600; sem voto em 600, vale o codigo do
        // estatico mais perto do Kid. Provado nos dois
        // PCs com dados reais: na sala do Cartman os
        // dois leram 10234 (60 votos, unanime) - a rua
        // e 10204 e Kupa Keep e 10202: cada segmento
        // mora na sua faixa de coordenadas. Falha em
        // qualquer ponto, ou Kid nao achado, = 0 (area
        // desconhecida; o fantasma nao escreve).
        uint tableBase = ReadU32(0x1F74CA8);
        if (tableBase == 0 || tableBase < 0x10000 || tableBase >= 0x7F000000) return 0;
        int total = 1500 * 0x18;
        byte[] tab = new byte[total];
        int chunk = 0x3000;
        for (int off = 0; off < total; off += chunk)
        {
            int want = chunk;
            if (off + want > total) want = total - off;
            byte[] tmp = new byte[want];
            IntPtr r;
            bool ok = ReadProcessMemory(handle, new IntPtr((long)tableBase + off), tmp, want, out r);
            int got = 0;
            if (ok) got = r.ToInt32();
            if (got > want) got = want;
            if (got > 0) Array.Copy(tmp, 0, tab, off, got);
        }
        bool kidFound = false;
        float kx = 0, ky = 0;
        List<int> scCodes = new List<int>(); List<string> scN = new List<string>();
        List<float> scX = new List<float>();
        List<float> scY = new List<float>();
        byte[] blk = new byte[0x80];
        for (int i = 0; i < 1500; i++)
        {
            uint obj = BitConverter.ToUInt32(tab, i * 0x18);
            if (obj == 0) continue;
            for (int z = 0; z < blk.Length; z++) blk[z] = 0;
            IntPtr br;
            ReadProcessMemory(handle, new IntPtr((long)obj), blk, 0x80, out br);
            string nome = ReadNameFrom(blk);
            if (nome.Length == 0) continue;
            if (nome.IndexOf('?') >= 0) continue;
            float x = BitConverter.ToSingle(blk, 0x10);
            float y = BitConverter.ToSingle(blk, 0x18);
            if (float.IsNaN(x) || float.IsNaN(y)) continue;
            if (float.IsInfinity(x) || float.IsInfinity(y)) continue;
            if (nome == "_player_1")
            {
                if (!kidFound) { kidFound = true; kx = x; ky = y; }
                continue;
            }
            int code = ParseAreaCode(nome);
            if (code < 0) continue;
            scCodes.Add(code); scN.Add(nome);
            scX.Add(x);
            scY.Add(y);
        }
        censoC = scCodes; censoN = scN; censoX = scX; censoY = scY;
        if (!kidFound) return 0;
        if (scCodes.Count == 0) return 0;
        int best = VoteInRadius(scCodes, scX, scY, kx, ky, 200.0);
        if (best != 0) return best;
        best = VoteInRadius(scCodes, scX, scY, kx, ky, 600.0);
        if (best != 0) return best;
        double bd = double.MaxValue;
        int bc = 0;
        for (int i = 0; i < scCodes.Count; i++)
        {
            double ddx = (double)scX[i] - (double)kx;
            double ddy = (double)scY[i] - (double)ky;
            double dist = Math.Sqrt(ddx * ddx + ddy * ddy);
            if (dist < bd) { bd = dist; bc = scCodes[i]; }
        }
        return bc;
    }

    public bool Open(int p)
    {
        pid = p;
        handle = OpenProcess(0x0400 | 0x0010 | 0x0020 | 0x0008, false, pid);
        return handle != IntPtr.Zero;
    }

    public bool Resolve()
    {
        uint tableBase = ReadU32(0x1F74CA8);
        uint slotPtr = ReadU32(0x1F70B10);
        if (tableBase == 0 || slotPtr == 0) { ChainValid = false; ResolveInfo = "cadeia vazia (jogo ainda carregando?)"; return false; }
        uint idHi = ReadU32((long)slotPtr + 0x24);
        long entry = (long)tableBase + (idHi & 0xFFFF) * 0x18;
        uint pool = ReadU32(entry);
        if (pool == 0) { ChainValid = false; ResolveInfo = "pool vazio"; return false; }
        // v1.6.20: le os personagens direto da tabela do jogo. Antes
        // procurava so nos 128 KB depois do Kid; dentro da casa o
        // Butters pode ficar mais longe que isso, ou antes do Kid.
        Dictionary<long, int> vivos = new Dictionary<long, int>();
        byte[] tabV = ReadRaw(tableBase, 1500 * 0x18);
        if (tabV == null) { ChainValid = false; ResolveInfo = "tabela nao leu"; return false; }
        long rk = 0;
        List<long> exacts = new List<long>();
        for (int i = 0; i < 1500; i++)
        {
            long rec = BitConverter.ToUInt32(tabV, i * 0x18);
            if (rec == 0) continue;
            byte[] cab = ReadRaw(rec, 0x48);
            if (cab == null || BitConverter.ToUInt32(cab, 0) != 0xBFB3C4) continue;
            string nome = ReadNameFrom(cab);
            if (nome == "_player_1") { if (rk == 0 || rec == pool) rk = rec; }
            else if (nome == "butters") exacts.Add(rec);
            else continue;
            vivos[rec] = i;
        }
        if (rk == 0) { ChainValid = false; ResolveInfo = "registro _player_1 nao achado na tabela"; return false; }
        // Companion: valida cada candidato de nome EXATO
        // "butters" (DS -> handle -> sanidade 0.400 no
        // elem). Entre os validos, vence o de MENOR
        // distancia pro Kid (o companion vivo anda colado
        // no jogador; copia de cutscene fica longe). Se o
        // espelho do Kid for NaN, vale o primeiro valido
        // (o fb* guarda esse reserva).
        float kx = ReadF(rk + 0x10);
        float ky = ReadF(rk + 0x18);
        bool kidOk = !float.IsNaN(kx) && !float.IsNaN(ky);
        long rb = 0, elem = 0;
        uint H = 0;
        long fbRec = 0, fbElem = 0;
        uint fbH = 0;
        double bestDist = double.MaxValue;
        for (int c = 0; c < exacts.Count; c++)
        {
            long cand = exacts[c];
            uint dsC = ReadU32(cand + 0x60);
            if (dsC == 0) continue;
            uint hC = ReadU32((long)dsC + 0x34);
            if (hC == 0 || hC > 0x10000) continue;
            long elC = 0x12FAFA0 + (long)hC * 0x1840;
            float meioC = ReadF(elC + 0x1C);
            if (float.IsNaN(meioC)) continue;
            if (Math.Abs(meioC - 0.4f) >= 0.01f) continue;
            if (fbRec == 0) { fbRec = cand; fbElem = elC; fbH = hC; }
            if (!kidOk) continue;
            float bx = ReadF(cand + 0x10);
            float by = ReadF(cand + 0x18);
            if (float.IsNaN(bx) || float.IsNaN(by)) continue;
            double ddx = (double)bx - (double)kx;
            double ddy = (double)by - (double)ky;
            double dist = Math.Sqrt(ddx * ddx + ddy * ddy);
            if (dist < bestDist) { bestDist = dist; rb = cand; elem = elC; H = hC; }
        }
        if (rb == 0 && fbRec != 0) { rb = fbRec; elem = fbElem; H = fbH; }
        if (rb == 0) { ChainValid = false; ResolveInfo = "butters valido nao achado (exatos: " + exacts.Count + ")"; return false; }
        Quem qn = new Quem(); qn.Tab = tableBase; qn.RecK = rk; qn.RecB = rb;
        qn.SlotK = tableBase + vivos[rk] * 0x18L; qn.SlotB = tableBase + vivos[rb] * 0x18L;
        qn.IdK = BitConverter.ToUInt64(tabV, vivos[rk] * 0x18 + 8); qn.IdB = BitConverter.ToUInt64(tabV, vivos[rb] * 0x18 + 8);
        lock (quemLock)
        {
        Quem qa = quem;
        // Sala nova (outro registro): pode voltar a escrever.
        if (qa == null || qa.IdB != qn.IdB || qa.RecB != qn.RecB || qa.IdK != qn.IdK) System.Threading.Interlocked.Exchange(ref seguraAte, -1);
        uint hk = ReadU32((long)ReadU32(rk + 0x60) + 0x34);
        elemKid = hk == 0 || hk > 0x10000 || Math.Abs(ReadF(0x12FAFA0 + (long)hk * 0x1840 + 0x0C) - kx) > 1f ? 0 : 0x12FAFA0 + (long)hk * 0x1840;
        recKid = rk; recBut = rb; elemBut = elem;
        // No de animacao (id=12) do companion, pro olhar
        // (v1.6.4) e pro passo (v1.6.5). Se nao achar,
        // o sync roda igual a v1.6.3 (so posicao,
        // olhar=off, passo=off).
        FindNode12();
        node12Kid = FindAnimNode(recKid);
        quem = qn;
        ChainValid = true;
        }
        MyAreaCode = ComputeAreaCode();
        ResolveInfo = "OK elem=0x" + elem.ToString("X8") + " H=0x" + H.ToString("X") + (LookOn ? " olhar=on" : " olhar=off");
        return true;
    }

    long FindAnimNode(long rec)
    {
        uint ds = ReadU32(rec + 0x60);
        if (ds == 0 || ReadU32((long)ds + 0x0C) != (uint)rec) return 0;
        long node = (long)ds;
        for (int i = 0; i < 128 && node != 0; i++)
        {
            if (ReadU32(node + 0x04) == 12) return node;
            node = (long)ReadU32(node + 0x14);
        }
        return 0;
    }

    bool FindNode12()
    {
        // Caminha a cadeia de componentes do companion:
        // DS = [record+0x60]; o DS e o no id=1; id em
        // [no+0x04], proximo em [no+0x14]; ancora
        // [DS+0x0C] == record. Procura o no id=12 (o de
        // animacao, onde moram as direcoes +0x314 e
        // +0x318 e os codigos de locomocao +0x20 e
        // +0x18). Mesma caminhada do MedeFantasma2.
        // Nao achar NAO e erro: o sync roda sem a
        // correcao do olhar, igual a v1.6.3.
        node12But = 0;
        LookOn = false;
        if (recBut == 0) return false;
        uint ds = ReadU32(recBut + 0x60);
        if (ds == 0) return false;
        uint anchor = ReadU32((long)ds + 0x0C);
        if (anchor != (uint)recBut) return false;
        long node = (long)ds;
        for (int i = 0; i < 128; i++)
        {
            if (node == 0) break;
            uint id = ReadU32(node + 0x04);
            if (id == 12)
            {
                node12But = node;
                LookOn = true;
                return true;
            }
            uint next = ReadU32(node + 0x14);
            if (next == 0) break;
            node = (long)next;
        }
        return false;
    }

    // v1.6.32: so aceita pacotes do IP escolhido.
    IPAddress soDele = null; public volatile int DeOutro = 0;
    public void Start(string partnerIp, int port)
    {
        soDele = IPAddress.Parse(partnerIp);
        clock.Start();
        udpSend = new UdpClient();
        udpSend.Connect(partnerIp, port);
        udpRecv = new UdpClient(port);
        running = true;
        timeBeginPeriod(1);
        tSend = new Thread(SendLoop); tSend.IsBackground = true; tSend.Start();
        tRecv = new Thread(RecvLoop); tRecv.IsBackground = true; tRecv.Start();
        tWrite = new Thread(WriteLoop); tWrite.IsBackground = true; tWrite.Start();
        tGuard = new Thread(GuardLoop); tGuard.IsBackground = true; tGuard.Start();
        tArea = new Thread(AreaLoop); tArea.IsBackground = true; tArea.Start();
        tPausa = new Thread(PausaLoop); tPausa.IsBackground = true; tPausa.Start();
        tPeido = new Thread(PeidoLoop); tPeido.IsBackground = true; tPeido.Start();
        tQuebra = new Thread(QuebraLoop); tQuebra.IsBackground = true; tQuebra.Start();
        tMissao = new Thread(MissaoLoop); tMissao.IsBackground = true; tMissao.Start();
    }

    void SendLoop()
    {
        while (running)
        {
            try
            {
                if (!ChainValid) { sendHavePrev = false; Thread.Sleep(200); continue; }
                float x = ReadF(recKid + 0x10);
                float y = ReadF(recKid + 0x18);
                if (!float.IsNaN(x) && !float.IsNaN(y) && !KidValido(x, y))
                {
                    ZeroEnvio++; sendHavePrev = false;
                    Thread.Sleep(20);
                    continue;
                }
                if (!float.IsNaN(x) && !float.IsNaN(y))
                {
                    // Velocidade do PROPRIO Kid (v1.6.3):
                    // diferenca entre leituras consecutivas
                    // do espelho, suavizada por media
                    // exponencial (alfa 0.5). Parado
                    // (velocidade < 0.5 un/s) manda zero.
                    // Teleporte ou troca de area
                    // (velocidade > 60 un/s) tambem zera:
                    // nao e movimento real. dt fora da
                    // faixa sadia (leitura travada ou salto
                    // de tempo) zera e recomeca a medida.
                    long agoraMs = clock.ElapsedMilliseconds;
                    // v1.6.10: manda assim que o jogo muda a posicao
                    // (ritmo dele); parado, repete a cada 45 ms.
                    WatchKidAttack();
                    AnotaGolpe();
                    if (sendHavePrev && x == sendPrevX && y == sendPrevY && atkSeq == seqEnviado && agoraMs - sendPrevMs < 45)
                    {
                        Thread.Sleep(2);
                        continue;
                    }
                    seqEnviado = atkSeq;
                    float svx = 0, svy = 0;
                    if (sendHavePrev)
                    {
                        double dt = (agoraMs - sendPrevMs) / 1000.0;
                        if (dt >= 0.001 && dt <= 0.5)
                        {
                            double ivx = ((double)x - (double)sendPrevX) / dt;
                            double ivy = ((double)y - (double)sendPrevY) / dt;
                            double ispd = Math.Sqrt(ivx * ivx + ivy * ivy);
                            if (ispd > 60.0)
                            {
                                sendVelX = 0; sendVelY = 0;
                            }
                            else
                            {
                                sendVelX = (float)((double)sendVelX + 0.5 * (ivx - (double)sendVelX));
                                sendVelY = (float)((double)sendVelY + 0.5 * (ivy - (double)sendVelY));
                            }
                            double sspd = Math.Sqrt((double)sendVelX * sendVelX + (double)sendVelY * sendVelY);
                            if (sspd >= 0.5) { svx = sendVelX; svy = sendVelY; }
                            else { sendVelX = 0; sendVelY = 0; }
                        }
                        else
                        {
                            sendVelX = 0; sendVelY = 0;
                        }
                    }
                    sendPrevX = x; sendPrevY = y; sendPrevMs = agoraMs; sendHavePrev = true;
                    // Pacote v1.6.3: 20 bytes = x, y,
                    // codigo de area, vx, vy.
                    long kn = node12Kid;
                    int kdir = kn == 0 ? -1 : (int)ReadU32(kn + 0x318);
                    byte[] b = new byte[28];
                    Array.Copy(BitConverter.GetBytes(atkSeq), 0, b, 20, 4);
                    Array.Copy(BitConverter.GetBytes(kdir), 0, b, 24, 4);
                    Array.Copy(BitConverter.GetBytes(x), 0, b, 0, 4);
                    Array.Copy(BitConverter.GetBytes(y), 0, b, 4, 4);
                    Array.Copy(BitConverter.GetBytes(MyAreaCode), 0, b, 8, 4);
                    Array.Copy(BitConverter.GetBytes(svx), 0, b, 12, 4);
                    Array.Copy(BitConverter.GetBytes(svy), 0, b, 16, 4);
                    udpSend.Send(b, b.Length);
                    SentCount++;
                }
            }
            catch { Thread.Sleep(14); }
            Thread.Sleep(2);
        }
    }

    void RecvLoop()
    {
        while (running)
        {
            try
            {
                IPEndPoint ep = new IPEndPoint(IPAddress.Any, 0);
                byte[] b = udpRecv.Receive(ref ep);
                if (soDele != null && !ep.Address.Equals(soDele)) { DeOutro++; continue; }
                if (RecebeQuebra(b) || RecebeGar(b) || RecebePeido(b) || RecebeArco(b) || RecebeMissao(b) || RecebeVars(b) || RecebeAncoras(b) || RecebeBatalha(b) || RecebeVida(b) || RecebeAli(b) || RecebeTurno(b) || RecebeMae(b) || RecebeRua(b) || RecebePasseio(b)) continue;
                if (b.Length == 20 || b.Length == 28)
                {
                    int lado = -1;
                    if (b.Length == 28)
                    {
                        int seq = BitConverter.ToInt32(b, 20);
                        int ad = BitConverter.ToInt32(b, 24);
                        if (ad >= 0 && ad <= 3) lado = ad;
                        if (lastRemoteSeq >= 0 && seq != lastRemoteSeq && seq != 0 && ad >= -1 && ad <= 3)
                        {
                            pendingDir = Math.Max(0, ad); AtkRecv++;
                        }
                        lastRemoteSeq = seq;
                    }
                    float px = BitConverter.ToSingle(b, 0);
                    float py = BitConverter.ToSingle(b, 4);
                    int pc = BitConverter.ToInt32(b, 8);
                    if (px == 0f && py == 0f) { ZeroRecebido++; continue; }
                    float pvx = BitConverter.ToSingle(b, 12);
                    float pvy = BitConverter.ToSingle(b, 16);
                    if (!float.IsNaN(px) && !float.IsNaN(py) &&
                        !float.IsNaN(pvx) && !float.IsNaN(pvy) &&
                        Math.Abs(px) < 10000f && Math.Abs(py) < 10000f &&
                        Math.Abs(pvx) < 1000f && Math.Abs(pvy) < 1000f)
                    {
                        // Empilha o alvo no buffer de
                        // interpolacao (instante de
                        // chegada + posicao + velocidade
                        // de quem mandou). O escritor le
                        // o buffer e repete o caminho com
                        // ~70 ms de atraso (v1.6.3).
                        long agoraMs = clock.ElapsedMilliseconds;
                        lock (bufLock)
                        {
                            bufT[bufHead] = agoraMs;
                            bufX[bufHead] = px;
                            bufY[bufHead] = py;
                            bufVX[bufHead] = pvx;
                            bufVY[bufHead] = pvy;
                            bufDir[bufHead] = lado;
                            bufHead = (bufHead + 1) % BUF_N;
                            if (bufCount < BUF_N) bufCount++;
                        }
                        PartnerAreaCode = pc;
                        // Taxa de pacotes/s: media movel
                        // (exponencial) do intervalo entre
                        // chegadas, pro status da tela.
                        if (lastRecvMs > 0)
                        {
                            long iv = agoraMs - lastRecvMs;
                            if (iv > 0 && iv < 2000)
                            {
                                if (recvIntervalEma <= 0) recvIntervalEma = iv;
                                else recvIntervalEma = recvIntervalEma + 0.1f * (iv - recvIntervalEma);
                                if (recvIntervalEma > 0) RecvRatePerSec = 1000f / recvIntervalEma;
                            }
                        }
                        lastRecvMs = agoraMs;
                        System.Threading.Interlocked.Exchange(ref lastPktMs, agoraMs);
                        RecvCount++;
                    }
                }
            }
            catch { Thread.Sleep(20); }
        }
    }

    static readonly int[] OFFS = { 0x0C, 0x2C, 0x40, 0x48, 0x50, 0x58, 0x8C, 0xAC, 0x11C, 0x13C };

    static float SmoothDampAxis(float current, float target, ref float vel, float smoothTime, float dt)
    {
        // SmoothDamp classico: perseguicao suave com velocidade.
        float omega = 2.0f / smoothTime;
        float x = omega * dt;
        float exp = 1.0f / (1.0f + x + 0.48f * x * x + 0.235f * x * x * x);
        float change = current - target;
        float temp = (vel + omega * change) * dt;
        vel = (vel - omega * temp) * exp;
        float output = target + (change + temp) * exp;
        if ((target - current > 0.0f) == (output > target))
        {
            output = target;
            vel = (output - target) / dt;
        }
        return output;
    }

    bool ComputeAim(long now, out float aimX, out float aimY)
    {
        // Ponto que o escritor persegue (v1.6.3): o
        // caminho do parceiro no instante (agora - 70
        // ms), lido do buffer de interpolacao. Copia os
        // alvos em ordem cronologica e trabalha sem a
        // trava. Regras:
        // - dois alvos cercando o instante: INTERPOLA
        //   linearmente entre eles;
        // - salto > 12 entre os dois: teleporte - vale
        //   o ponto mais novo, sem interpolar;
        // - so alvo mais velho que o instante (pacote
        //   atrasou): extrapola com a velocidade DELE,
        //   no maximo 0.15s pra frente; velocidade
        //   absurda (> 60 un/s) nao extrapola;
        // - so alvo mais novo que o instante: vale o
        //   mais antigo da fila.
        aimX = 0; aimY = 0;
        int n;
        long[] ts;
        float[] xs, ys, vxs, vys;
        int[] ds;
        lock (bufLock)
        {
            n = bufCount;
            ts = new long[n];
            xs = new float[n]; ys = new float[n];
            vxs = new float[n]; vys = new float[n];
            ds = new int[n];
            int start = (bufHead - bufCount + BUF_N) % BUF_N;
            for (int i = 0; i < n; i++)
            {
                int idx = (start + i) % BUF_N;
                ts[i] = bufT[idx]; xs[i] = bufX[idx]; ys[i] = bufY[idx];
                vxs[i] = bufVX[idx]; vys[i] = bufVY[idx];
                ds[i] = bufDir[idx];
            }
        }
        if (n == 0) return false;
        long renderT = now - 70;
        int a = -1;
        for (int i = 0; i < n; i++)
        {
            if (ts[i] <= renderT) a = i; else break;
        }
        // Lado do pacote pra onde o fantasma esta indo agora.
        aimDir = ds[Math.Min(a + 1, n - 1)];
        if (a < 0)
        {
            aimX = xs[0]; aimY = ys[0];
            return true;
        }
        int bIdx = a + 1;
        if (bIdx < n)
        {
            double ddx = (double)xs[bIdx] - (double)xs[a];
            double ddy = (double)ys[bIdx] - (double)ys[a];
            double dist = Math.Sqrt(ddx * ddx + ddy * ddy);
            long span = ts[bIdx] - ts[a];
            if (dist > 12.0 || span <= 0)
            {
                aimX = xs[bIdx]; aimY = ys[bIdx];
                return true;
            }
            double alpha = (double)(renderT - ts[a]) / (double)span;
            aimX = (float)((double)xs[a] + ddx * alpha);
            aimY = (float)((double)ys[a] + ddy * alpha);
            return true;
        }
        double ahead = (renderT - ts[a]) / 1000.0;
        if (ahead < 0) ahead = 0;
        if (ahead > 0.15) ahead = 0.15;
        double svx = (double)vxs[a];
        double svy = (double)vys[a];
        double spd = Math.Sqrt(svx * svx + svy * svy);
        if (spd > 60.0) { aimX = xs[a]; aimY = ys[a]; return true; }
        aimX = (float)((double)xs[a] + svx * ahead);
        aimY = (float)((double)ys[a] + svy * ahead);
        return true;
    }

    void WriteLoop()
    {
        System.Diagnostics.Stopwatch sw = System.Diagnostics.Stopwatch.StartNew();
        while (running)
        {
            Thread.Sleep(0);
            lock (quemLock) {
            long now = clock.ElapsedMilliseconds;
            long lastPkt = System.Threading.Interlocked.Read(ref lastPktMs);
            int myC = MyAreaCode;
            int paC = PartnerAreaCode;
            bool areaDiff = (paC != 0 && myC != 0 && paC != myC);
            AreaDifferent = areaDiff;
            bool areaOk = (myC != 0 && paC == myC);
            bool fresh = (lastPkt > 0 && now - lastPkt < 2000);
            StalePaused = ChainValid && areaOk && !fresh;
            // INTERPOLACAO COM ATRASO (v1.6.3): o
            // ponto perseguido sai do buffer de
            // interpolacao - o caminho do parceiro
            // repetido com ~70 ms de atraso, liso
            // entre os pacotes (ver ComputeAim). Sem
            // alvo no buffer, nao escreve neste ciclo.
            // Snap (> 12) e zona morta passam a medir
            // contra esse ponto interpolado.
            float effX = 0, effY = 0;
            bool haveAim = false;
            bool atacando = AttackTick(now, ChainValid && areaOk && fresh);
            if (ChainValid && areaOk && fresh) haveAim = ComputeAim(now, out effX, out effY);
            // v1.6.31: converte para o lugar desta rua neste PC. Enquanto
            // nao sabe a diferenca, espera (parceiro antigo: como antes).
            if (haveAim && temAnc) { if (desArea == myC) { effX += desX; effY += desY; } else haveAim = false; }
            // v1.6.13: na troca de sala chega por ~0,5 s a posicao da
            // sala antiga (~3000 un longe). Nao aplica.
            if (haveAim && Math.Abs(effX - ReadF(recKid + 0x10)) + Math.Abs(effY - ReadF(recKid + 0x18)) > 500f) { haveAim = false; if (Writing) OutraSala++; }
            if (ChainValid && areaOk && fresh && haveAim && !cede)
            {
                Writing = true;
                if (Segura() || !Existe()) { gravou = false; Thread.Sleep(2); continue; }
                double dt = sw.Elapsed.TotalSeconds;
                sw.Restart();
                if (dt > 0.05) dt = 0.05;
                if (dt < 0.0001) dt = 0.0001;
                if (!haveCur) { curX = effX; curY = effY; velX = 0; velY = 0; haveCur = true; }
                float dx = effX - curX;
                float dy = effY - curY;
                double dist = Math.Sqrt((double)(dx * dx + dy * dy));
                double spd = Math.Sqrt((double)(velX * velX + velY * velY));
                if (dist > 12.0)
                {
                    // Alvo longe: encaixa direto.
                    curX = effX; curY = effY; velX = 0; velY = 0;
                    aimHavePrev = false;
                    aimVelX = 0; aimVelY = 0;
                    stepRunning = false;
                    StepState = 0;
                }
                else if (dist < 0.02 && spd < 0.05)
                {
                    // Zona morta: parado, sem micro-tremer.
                    curX = effX; curY = effY; velX = 0; velY = 0;
                }
                else
                {
                    // SmoothDamp ADAPTATIVO (v1.6.3):
                    // longe do ponto (> 2 un) responde
                    // rapido (0.04s); pertinho (< 0.5
                    // un) amacia (0.09s) pra matar a
                    // tremida parado, sem deixar a
                    // perseguicao lerda. No meio do
                    // caminho, mistura linear dos dois.
                    float st;
                    if (dist > 2.0) st = 0.04f;
                    else if (dist < 0.5) st = 0.09f;
                    else st = (float)(0.09 - ((dist - 0.5) / 1.5) * 0.05);
                    curX = SmoothDampAxis(curX, effX, ref velX, st, (float)dt);
                    curY = SmoothDampAxis(curY, effY, ref velY, st, (float)dt);
                }
                // v1.6.18: o objeto saiu longe de onde o kit deixou: a sala
                // mudou e ele pode ser de outro (ate do Kid). Nao escreve.
                long mvAntes = mover;
                if (gravou && PausaOn && mvAntes != 0 && Math.Abs(ReadF(mvAntes + 0x12C) - gravX) + Math.Abs(ReadF(mvAntes + 0x134) - gravY) > 10f)
                {
                    desconfia = true; cede = true;
                    continue;
                }
                MedePulo(now, effX, effY);
                bool gravouAntes = gravou; float gravAX = gravX, gravAY = gravY;
                gravX = curX; gravY = curY; gravou = true;
                for (int i = 0; i < OFFS.Length; i += 2)
                {
                    WriteF(elemBut + OFFS[i], curX);
                    WriteF(elemBut + OFFS[i + 1], curY);
                }
                WriteF(recBut + 0x10, curX);
                WriteF(recBut + 0x18, curY);
                // v1.6.12: o objeto de movimento guarda uma copia da
                // posicao e o jogo a grava de volta no Butters (569
                // de 573 pulos medidos). A copia anda junto.
                long mvPos = mover;
                if (PausaOn && !cede && mvPos != 0 && mvPos == mvAntes && ReadU32(mvPos) == VT_MOVER && (!gravouAntes || Math.Abs(ReadF(mvPos + 0x12C) - gravAX) + Math.Abs(ReadF(mvPos + 0x134) - gravAY) <= 10f))
                {
                    WriteF(mvPos + 0x12C, curX);
                    WriteF(mvPos + 0x134, curY);
                    // v1.6.13: as outras posicoes guardadas tambem.
                    WriteF(mvPos + 0x2B8, curX); WriteF(mvPos + 0x2C0, curY);
                    WriteF(mvPos + 0x3F8, curX); WriteF(mvPos + 0x400, curY);
                    // v1.6.14: andando, a posicao vem de outro objeto.
                    // v1.6.30: quem grava nele e o jogo (ver StubQuebra).
                    if (hdrQ != 0 && QuebraOn)
                    {
                        byte[] pd = new byte[12]; pd[0] = 3;
                        Array.Copy(BitConverter.GetBytes(curX), 0, pd, 4, 4); Array.Copy(BitConverter.GetBytes(curY), 0, pd, 8, 4);
                        WriteRaw(hdrQ + 0x2C, pd);
                    }
                }
                // OLHAR (v1.6.4): a DIRECAO DO
                // DESLOCAMENTO do ponto-alvo, escrita
                // no no id=12 do companion (+0x318
                // desejada e +0x314 atual), a cada
                // ciclo, na mesma taxa das escritas de
                // posicao. A velocidade do alvo e
                // medida em janelas de ~30 ms (o laco
                // de escrita gira rapido demais pra
                // medir ciclo a ciclo). Parado
                // (velocidade <= 1.0 un/s) NAO escreve
                // direcao: ele fica com o ultimo olhar.
                if (aimHavePrev && now - aimPrevMs >= 30)
                {
                    double adt = (now - aimPrevMs) / 1000.0;
                    aimVelX = (float)(((double)effX - (double)aimPrevX) / adt);
                    aimVelY = (float)(((double)effY - (double)aimPrevY) / adt);
                    aimPrevX = effX; aimPrevY = effY; aimPrevMs = now;
                }
                if (!aimHavePrev)
                {
                    aimPrevX = effX; aimPrevY = effY; aimPrevMs = now;
                    aimHavePrev = true;
                    aimVelX = 0; aimVelY = 0;
                }
                double aspd = Math.Sqrt((double)aimVelX * aimVelX + (double)aimVelY * aimVelY);
                if (aspd > 1.0)
                {
                    double avx = Math.Abs((double)aimVelX);
                    double avy = Math.Abs((double)aimVelY);
                    int raw;
                    double dom, other;
                    if (avx >= avy) { raw = aimVelX > 0 ? 1 : 0; dom = avx; other = avy; }
                    else { raw = aimVelY > 0 ? 2 : 3; dom = avy; other = avx; }
                    if (aimDir >= 0)
                    {
                        // v1.6.10: usa o lado real do parceiro.
                        lookBucket = aimDir;
                        lookCand = -1;
                    }
                    else if (lookBucket < 0)
                    {
                        lookBucket = raw;
                        lookCand = -1;
                    }
                    else if (raw == lookBucket)
                    {
                        lookCand = -1;
                    }
                    else if (dom >= 1.3 * other)
                    {
                        // Eixo novo domina com margem:
                        // troca na hora.
                        lookBucket = raw;
                        lookCand = -1;
                    }
                    else
                    {
                        // Sem margem: so troca se a
                        // direcao nova persistir ~80 ms
                        // (evita piscar nas diagonais).
                        if (lookCand != raw) { lookCand = raw; lookCandMs = now; }
                        else if (now - lookCandMs >= 80) { lookBucket = raw; lookCand = -1; }
                    }
                    LookDir = lookBucket;
                    // PASSO: 77 = w_walk, 79 = w_sprint (o Butters nao tem w_run).
                    if (stepRunning) { if (aspd < 6.2) stepRunning = false; }
                    else if (aspd > 6.8) { stepRunning = true; }
                    uint stepCode = stepRunning ? 79u : 77u;
                    StepState = stepRunning ? 2 : 1;
                    if (atacando) SoltaPasso();
                    else if (node12But != 0 && lookBucket >= 0) Andando(node12But, stepCode, (uint)lookBucket, now);
                }
                else
                {
                    if (atacando) SoltaPasso(); else Parou(now, false);
                    lookCand = -1;
                    StepState = 0;
                    stepRunning = false;
                }
            }
            else
            {
                if (!atacando) Parou(now, true);
                Writing = false;
                gravou = false;
                haveCur = false;
                velX = 0; velY = 0;
                aimHavePrev = false;
                aimVelX = 0; aimVelY = 0;
                lookCand = -1;
                StepState = 0;
                stepRunning = false;
                Thread.Sleep(5);
            }
            }
        }
    }

    // v1.6.11: registro trocado (sala nova) ou Kid em (0,0)
    // nao e posicao de verdade. Nao manda, nao aceita, e
    // procura os personagens de novo na hora.
    public volatile int ZeroEnvio = 0, ZeroRecebido = 0;
    bool KidValido(float x, float y)
    {
        return !(x == 0f && y == 0f) && ReadU32(recKid) == 0xBFB3C4;
    }
    string buscaInfo = "achou";
    void GuardLoop()
    {
        long ultimo = clock.ElapsedMilliseconds;
        while (running)
        {
            Thread.Sleep(100);
            long passou = clock.ElapsedMilliseconds - ultimo;
            bool ruim = ChainValid && (!KidValido(ReadF(recKid + 0x10), ReadF(recKid + 0x18)) || ReadU32(recBut) != 0xBFB3C4 || !Existe());
            if (passou < 5000 && !(passou >= 200 && (ruim || !ChainValid))) continue;
            string info; bool achou = false;
            try { achou = Resolve(); info = achou ? "achou" : ResolveInfo; } catch (Exception ex) { ChainValid = false; info = "erro " + ex.Message; }
            // Anota quando perde e quando acha os personagens.
            if (info != buscaInfo && Fontes.Count < 300) Fontes.Add("t=" + clock.ElapsedMilliseconds + " personagens: " + info + " area=" + MyAreaCode);
            buscaInfo = info;
            ultimo = clock.ElapsedMilliseconds;
        }
    }

    void MandaAncoras() { try { byte[] p = PacoteAncoras(); if (p != null) udpSend.Send(p, p.Length); } catch {} }
    void AreaLoop()
    {
        // Recalcula o codigo da area a cada ~2s (troca de
        // area muda os records perto do Kid; o censo pela
        // tabela de entidades acompanha sozinho).
        while (running)
        {
            try
            {
                if (ChainValid) { int c = ComputeAreaCode(); MontaAncoras(c); MandaAncoras(); MyAreaCode = c; }
                else { MyAreaCode = 0; }
            }
            catch {}
            for (int i = 0; i < 4 && running; i++) { Thread.Sleep(500); if (i < 3 && ChainValid) MandaAncoras(); }
        }
    }

    public void Stop()
    {
        running = false;
        try { if (udpRecv != null) udpRecv.Close(); } catch {}
        try { if (udpSend != null) udpSend.Close(); } catch {}
        Thread.Sleep(150);
        if (tWrite != null) tWrite.Join(500);
        if (tPausa != null) tPausa.Join(3000);
        if (tQuebra != null) tQuebra.Join(2000);
        if (tMissao != null) tMissao.Join(2000);
        if (tPeido != null) tPeido.Join(6000);
        Devolve();
        SoltaArco();
        for (int i = 0; i < 100 && buscando; i++) Thread.Sleep(20);
        timeEndPeriod(1);
        Parou(0, true);
        Thread.Sleep(100);
        RemoveHook();
        DesligaQuebra(); DesligaRua();
        if (handle != IntPtr.Zero) { CloseHandle(handle); handle = IntPtr.Zero; }
    }
}

"@

Add-Type -TypeDefinition $cs -Language CSharp

$log = New-Object System.Collections.Generic.List[string]
$eventos = New-Object System.Collections.Generic.List[string]
$paiProc = $null
if ($Painel -and $Pai) { try { $paiProc = Get-Process -Id $Pai -ErrorAction Stop } catch { exit 1 } }
function Set-Painel($estado, $msg, $mais) {
    if (-not $Painel) { return }
    $o = @{ estado = $estado; msg = $msg; eventos = @($eventos.ToArray() | Select-Object -Last 20) }
    if ($mais) { foreach ($k in $mais.Keys) { $o[$k] = $mais[$k] } }
    try { [IO.File]::WriteAllText((Join-Path $Painel "ESTADO.json"), ($o | ConvertTo-Json -Compress)) } catch {}
}
# Launcher pediu pra sair, ou fechou, ou o jogo fechou.
function Test-Parar {
    if (-not $Painel) { return $false }
    return (Test-Path (Join-Path $Painel "SAIR")) -or ($paiProc -and $paiProc.HasExited) -or ($proc -and $proc.HasExited)
}
$log.Add("GHOST SYNC v1.6.59 - South Park Coop")

$proc = Get-Process | Where-Object { $_.ProcessName -like "*Stick of Truth*" } | Select-Object -First 1
if ($null -eq $proc) { Set-Painel "erro" "jogo"; Write-Host "Jogo nao encontrado. Abre o South Park primeiro."; exit 1 }
$g = New-Object SPGhost
if (-not $g.Open($proc.Id)) { Set-Painel "erro" "abrir"; Write-Host "Nao consegui abrir o jogo."; exit 1 }
# v1.6.53: liga antes do save, e espera no menu ate o save carregar.
$okRua = $g.LigaRua()
if ($okRua) { Write-Host "Moradores da rua: LIGADO" -ForegroundColor Green } else { Write-Host ("Moradores da rua: DESLIGADO (" + $g.RuaErro + ")") -ForegroundColor Yellow }
$log.Add("moradores da rua: " + $okRua + " " + $g.RuaErro + " elfos: " + $g.ElfoOn)
Write-Host ("Elfos da rua: " + $(if ($g.ElfoOn) { "LIGADO" } else { "DESLIGADO (o resto funciona)" }))
$okResolve = $false; $maxTent = $(if ($okRua) { 900 } else { 20 }); $esperou = $false
for ($tent = 1; $tent -le $maxTent; $tent++) {
    if (Test-Parar) { $null = $g.DesligaRua(); Set-Painel "fim" ""; exit 0 }
    $g.EpocaRua(); Set-Painel "procurando" $(if ($okRua -and $tent -gt 1) { "carregue" } else { "" })
    # Save acabou de carregar: so vale se 3 s depois ainda acha o Kid e o Butters.
    if ($g.Resolve()) { if (-not $esperou) { $okResolve = $true; break }; Start-Sleep -Seconds 3; if ($g.Resolve()) { $okResolve = $true; break } }
    $esperou = $true
    if ($tent -eq 1 -and $okRua) { Write-Host "Agora carregue o save no jogo, com o Butters no grupo." -ForegroundColor Cyan }
    if ($tent % 10 -eq 1) { Write-Host ("Procurando o jogo no mundo... (" + $tent + "/" + $maxTent + ") - " + $g.ResolveInfo) }
    if ($tent -lt $maxTent) { Start-Sleep -Seconds 1 }
}
if (-not $okResolve) {
    $null = $g.DesligaRua(); Set-Painel "erro" "mundo"
    Write-Host ("Cadeia nao resolveu: " + $g.ResolveInfo) -ForegroundColor Red
    Write-Host "Entra no MUNDO (fora de menu/cutscene) e tenta de novo."
    exit 1
}
Write-Host ("Cadeia OK: " + $g.ResolveInfo) -ForegroundColor Green
$log.Add("PID " + $proc.Id + " | " + $g.ResolveInfo)

if (-not $Painel) { $ip = Read-Host "IP Radmin do OUTRO PC (ex: 26.10.20.30)" }
$parsed = $null
if (-not [System.Net.IPAddress]::TryParse($ip, [ref]$parsed) -or
    $parsed.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) {
    $null = $g.DesligaRua(); Set-Painel "erro" "ip"
    Write-Host "IP invalido." -ForegroundColor Red
    exit 1
}
$meus = @(try { [Net.Dns]::GetHostAddresses([Net.Dns]::GetHostName()) | ForEach-Object { $_.ToString() } } catch {})
if ($ip -in $meus -or $ip -like "127.*") {
    $null = $g.DesligaRua(); Set-Painel "erro" "meuip"
    Write-Host "Esse IP e DESTE PC. Digite o IP do OUTRO PC." -ForegroundColor Red
    exit 1
}
$log.Add("parceiro: " + $ip + ":47777")
$r = $Papel.Trim().ToUpper()
if ($Painel -and $r -notin "S","N") { $null = $g.DesligaRua(); Set-Painel "erro" "papel"; exit 1 }
while ($r -notin "S","N") { $r = (Read-Host "Este PC e o HOST da historia? So UM dos dois pode ser (S/N)").Trim().ToUpper() }
$g.SouHost = $r -eq "S"
$log.Add("host da historia: " + $g.SouHost)
Write-Host ""
Write-Host "Os dois com o Butters de companion. O fantasma so aparece na MESMA area." -ForegroundColor Yellow
Write-Host "ATENCAO: v1.6.59 grava PULOS, FONTES, GOLPES, QUEBRADOS e MISSOES (.txt) ao sair com Q." -ForegroundColor Yellow
Write-Host "Nao rode junto com o InjetaAtaque nem o VigiaWorker." -ForegroundColor Yellow
if (-not $Painel) { Read-Host "Pronto? ENTER comeca a sincronia (Q para sair)" }

if ($g.InstallHook()) { Write-Host "Ataque: LIGADO" -ForegroundColor Green }
else { Write-Host "Ataque: DESLIGADO (hook nao instalou; o resto funciona)" -ForegroundColor Yellow }
$log.Add("hook de ataque: " + $g.HookOn)
$okPausa = $g.PreparaPausa()
if ($okPausa) { Write-Host "Pausa do seguir: PRONTA" -ForegroundColor Green }
else { Write-Host "Pausa do seguir: ainda procurando (o kit tenta de novo sozinho)" -ForegroundColor Yellow }
$log.Add("pausa no inicio: " + $okPausa)
$okQ = $g.LigaQuebra()
if ($okQ) { Write-Host "Objetos quebrados: LIGADO" -ForegroundColor Green }
else { Write-Host "Objetos quebrados: DESLIGADO (o resto funciona)" -ForegroundColor Yellow }
$log.Add("objetos quebrados: " + $okQ)
$okG = $okQ -and $g.PortaOn
if ($okG) { Write-Host "Garagens: LIGADO" -ForegroundColor Green }
else { Write-Host "Garagens: DESLIGADO (o resto funciona)" -ForegroundColor Yellow }
$log.Add("garagens: " + $okG)
$okM = $okQ -and $g.MissaoOn
if ($g.SouHost) { Write-Host "Historia: este PC e o HOST" -ForegroundColor Green }
elseif ($okM) { Write-Host "Historia: CONVIDADO, copia as missoes, os itens da historia e os amigos do host" -ForegroundColor Green }
else { Write-Host "Historia: DESLIGADO (o resto funciona)" -ForegroundColor Yellow }
$log.Add("avancar missao: " + $okM + " amigos: " + $g.AmigoOn)
$log.Add("mae do Cartman: " + ($okQ -and $g.MaeOn))
$okB = $okQ -and $g.BatalhaOn
if ($okB) { Write-Host "Batalha: LIGADO (o convidado entra na mesma do host)" -ForegroundColor Green }
else { Write-Host "Batalha: DESLIGADO (o resto funciona)" -ForegroundColor Yellow }
$log.Add("batalha: " + $okB + " gatilho: " + $g.GatilhoOn + " cena: " + $g.CenaOn + " vida igual: " + $g.VidaOn + " fim: " + $g.FimOn + " turnos: " + $g.TurnoOn + " golpe forte: " + $g.ForteOn + " vida do Kid e Butters: " + $g.AliadoOn + " dano pela metade: " + $g.MetadeOn + " um de cada vez: " + $g.OrdemOn)
$rc = $g.RuaContas; $log.Add("ruas sorteadas com o coop ligado, ate conectar: " + $rc)
if ($okRua -and $rc -eq 0) { $eventos.Add((Get-Date).ToString("HH:mm") + "|Moradores podem estar diferentes: conecte antes de carregar o save"); Write-Host "Moradores da rua podem estar diferentes: conecte ANTES de carregar o save." -ForegroundColor Yellow }
$g.Start($ip, 47777)
try {
Write-Host "Sincronizando... (tecla Q sai)" -ForegroundColor Green
Write-Host "Atraso de interpolacao: 70 ms (o fantasma repete o caminho do parceiro com esse atraso, pra andar continuo)." 
while ($true) {
    if (Test-Parar) { break }
    if (-not $Painel -and [Console]::KeyAvailable) {
        $k = [Console]::ReadKey($true)
        if ($k.KeyChar -eq 'q' -or $k.KeyChar -eq 'Q') { break }
    }
    $av = $g.PegaAvisos()
    if ($av.Count) { Write-Host ""; foreach ($a in $av) { Write-Host $a -ForegroundColor $(if ($a -like "*IGUAIS*" -or $a -like "Avancei*" -or $a -like "Amigo*" -or $a -like "Entrei*" -or $a -like "Batalha*") { "Green" } else { "Yellow" }) }; if ($av[0] -like "*DIFERENTES*") { try { [Console]::Beep(700, 250) } catch {} } }
    if ($Painel) {
        foreach ($a in $av) { if ($a -notlike " *") { $eventos.Add((Get-Date).ToString("HH:mm") + "|" + $a) } }
        Set-Painel "jogando" "" @{ recebidos = $g.RecvCount; missoes = $g.MissaoInfo; souHost = $g.SouHost; outroHost = $g.OutroHost; amigosAqui = $g.AmigosAqui; amigosLa = $g.AmigosLa; garagens = $okG; garagensFeitas = $g.PortaFeitas; objetosFeitos = $g.QuebraFeitos; minhaArea = $g.MyAreaCode; areaDele = $g.PartnerAreaCode; batalha = $g.BatalhaInfo; batalhasSeguidas = $g.BatalhasSeguidas }
    }
    $w = $g.Writing
    if ($g.StalePaused) { $w = "PAUSADO (sem pacotes)" }
    $mc = $g.MyAreaCode
    $pc = $g.PartnerAreaCode
    $ah = "OK (" + $mc + ")"
    if ($mc -eq 0) { $ah = "DESCONHECIDA" }
    elseif ($pc -ne $mc) { $ah = "DIFERENTE (minha=" + $mc + " parceiro=" + $pc + ")" }
    $ol = "off"
    if ($g.LookOn) {
        $ol = "on"
        if ($g.LookDir -eq 0) { $ol = "on(L)" }
        elseif ($g.LookDir -eq 1) { $ol = "on(R)" }
        elseif ($g.LookDir -eq 2) { $ol = "on(F)" }
        elseif ($g.LookDir -eq 3) { $ol = "on(B)" }
    }
    $passo = "off"
    if ($g.LookOn) {
        if ($g.StepState -eq 1) { $passo = "walk" }
        elseif ($g.StepState -eq 2) { $passo = "run" }
    }
    $st = "enviados=" + $g.SentCount + " recebidos=" + $g.RecvCount + " escrevendo=" + $w + " cadeia=" + $g.ChainValid + " area=" + $ah + " olhar=" + $ol + " passo=" + $passo + " rx/s=" + [math]::Round($g.RecvRatePerSec) + " atk env/rec/feito/falhou=" + $g.AtkSent + "/" + $g.AtkRecv + "/" + $g.AtkDone + "/" + $g.AtkFail
    $st += " pausa=" + $(if ($g.PausaOn) { "on" } else { "off" }) + "(" + $g.PausaReligou + ")"
    $st += " obj=" + $g.QuebraVistos + "/" + $g.QuebraFeitos + "/" + $g.QuebraFalhas
    $st += " garagem=" + $g.PortaVistas + "/" + $g.PortaFeitas + "/" + $g.PortaFalhas
    $st += " missoes=" + $g.MissaoInfo + $(if ($g.SouHost -and $g.OutroHost) { " ERRO:2 HOSTS" } elseif ($g.SouHost) { " host" } elseif ($g.OutroHost) { " convidado" } else { " sem host" })
    $st += " batalha=" + $g.BatalhaInfo + " " + $g.BatalhasAqui + "/" + $g.BatalhasSeguidas + "/" + $g.BatalhaFalhas
    $st += " amigos=" + $g.AmigosAqui + "/" + $g.AmigosLa
    $st += " arco=" + $(if ($g.ArcoInfo -eq "pronto") { "pronto" } else { "nao" }) + " " + $g.ArcoSent + "/" + $g.ArcoRecv + "/" + $g.ArcoDone + "/" + $g.ArcoFail
    $st += " peido=" + $(if ($g.PeidoPronto) { "pronto" } else { "nao" }) + " " + $g.PeidoSent + "/" + $g.PeidoRecv + "/" + $g.PeidoDone + "/" + $g.PeidoFail
    Write-Host ("`r" + $st + "   ") -NoNewline
    Start-Sleep -Milliseconds 500
}
}
finally {
    $perdida = $g.PausaPerdida(); $anda = $g.AndaGravadas()
    $rcF = $g.RuaContas; $elF = "sorteios=" + $g.ElfoVezes + " com elfos=" + $g.ElfoSim + " copiados do parceiro=" + $g.ElfoCopias; $g.Stop()
    $pp = Join-Path $PSScriptRoot "PULOS.txt"
    @("pulos detectados: " + $g.PuloTotal) + $g.Pulos | Out-File -FilePath $pp -Encoding ASCII
    Write-Host ("`nRelatorio salvo: " + $pp)
    $g.Fontes.ToArray() | Out-File -FilePath (Join-Path $PSScriptRoot "FONTES.txt") -Encoding ASCII
    $g.Quebras.ToArray() | Out-File -FilePath (Join-Path $PSScriptRoot "QUEBRADOS.txt") -Encoding ASCII
    $g.Golpes.ToArray() | Out-File -FilePath (Join-Path $PSScriptRoot "GOLPES.txt") -Encoding ASCII
    $g.Missoes.ToArray() | Out-File -FilePath (Join-Path $PSScriptRoot "MISSOES.txt") -Encoding ASCII
$g.Variaveis.ToArray() | Out-File -FilePath (Join-Path $PSScriptRoot "VARIAVEIS.txt") -Encoding ASCII
    $g.Npcs.ToArray() | Out-File -FilePath (Join-Path $PSScriptRoot "NPCS.txt") -Encoding ASCII
    $g.Batalhas.ToArray() | Out-File -FilePath (Join-Path $PSScriptRoot "BATALHAS.txt") -Encoding ASCII
}
$log.Add("ataques: enviados=" + $g.AtkSent + " recebidos=" + $g.AtkRecv + " feitos=" + $g.AtkDone + " falharam=" + $g.AtkFail)
$log.Add("arco: tiros enviados=" + $g.ArcoSent + " recebidos=" + $g.ArcoRecv + " feitos=" + $g.ArcoDone + " falharam=" + $g.ArcoFail + " situacao=" + $g.ArcoInfo + " arma devolvida=" + (-not $g.ArcoNaMao))
$log.Add("peidos: enviados=" + $g.PeidoSent + " recebidos=" + $g.PeidoRecv + " feitos=" + $g.PeidoDone + " falharam=" + $g.PeidoFail + " situacao=" + $g.PeidoInfo)
$log.Add("objetos: quebrados aqui=" + $g.QuebraVistos + " por pedido=" + $g.QuebraFeitos + " falhas=" + $g.QuebraFalhas)
$log.Add("garagens: mudaram aqui=" + $g.PortaVistas + " por pedido=" + $g.PortaFeitas + " falhas=" + $g.PortaFalhas)
$log.Add("missoes: " + $g.MissaoInfo + " diferentes=" + $g.MissaoDif + " copiadas do host=" + $g.MissaoFeitas + " falhas=" + $g.MissaoFalhas + " itens da historia=" + $g.ItensFeitos + " variaveis copiadas=" + $g.VarsFeitas + " falhas=" + $g.VarsFalhas + " outro era host=" + $g.OutroHost)
$log.Add("batalhas: aqui=" + $g.BatalhasAqui + " seguindo o host=" + $g.BatalhasSeguidas + " falhas=" + $g.BatalhaFalhas + " save ja passou=" + $g.LutasRecusadas + " | golpes nos inimigos: daqui=" + $g.GolpesDaqui + " do parceiro=" + $g.GolpesDele + " recusados=" + $g.GolpesRuins + " fim conferido=" + $g.FinsPedidos + " | vezes do Butters: copiadas=" + $g.TurnosFeitos + " na mao=" + $g.TurnosMao + " falhas=" + $g.TurnosFalhas + " golpes fortes=" + $g.FortesCertos + " perdidos=" + $g.FortesErrados + " cliques travados=" + $g.CliquesTravados + " | vida do Kid e Butters: golpes=" + $g.AliDanos + " curas=" + $g.AliCuras + " levantou=" + $g.AliLevantou + " igualou=" + $g.AliIguais + " recusados=" + $g.AliRuins)
$log.Add("moradores da rua: contas=" + $rcF + " ruas iguais=" + $g.RuasIguais + " devolvido=" + (-not $g.RuaOn))
$log.Add("elfos da rua: " + $elF + " conferidas iguais=" + $g.ElfosIguais + " diferentes=" + $g.ElfosDif + " devolvido=" + (-not $g.ElfoOn))
$log.Add("quem passeia: ligado=" + $g.PasseiaOn + " pedidos=" + $g.PasseiaPedidos + " levados fora da tela=" + $g.PasseiaPulos + " chegaram perto do host=" + $g.PasseiaIguais + " falhas=" + $g.PasseiaFalhas)
$log.Add("npcs: mae do Cartman igual ao host=" + $g.MaeFeitas + " falhas=" + $g.MaeFalhas)
$log.Add("amigos: aqui=" + $g.AmigosAqui + " parceiro=" + $g.AmigosLa + " copiados do host=" + $g.AmigosFeitos)
$log.Add("posicao invalida: nao enviadas=" + $g.ZeroEnvio + " ignoradas=" + $g.ZeroRecebido)
$log.Add("pausa: objeto achado=" + $g.PausaAchou + " vezes, bit religado=" + $g.PausaReligou + ", pulos=" + $g.PuloTotal)
$log.Add("pausa ligada dentro do jogo=" + $perdida + " vezes, posicao de outra sala ignorada=" + $g.OutraSala + ", troca de sala mais lenta=" + $g.TrocaMs + " ms")
$log.Add("trava contra crash: portas usadas=" + $g.Seguradas + ", escritas barradas=" + $g.Barradas)
$log.Add("pacotes de outro endereco ignorados=" + $g.DeOutro)
$log.Add("mesma rua em lugar diferente nos dois PCs=" + $g.VagasDif + " vezes")
$log.Add("posicao de andar gravada pelo jogo=" + $anda + " vezes")
$log.Add("jogo ainda aberto no fim=" + (-not $proc.HasExited))
$log.Add("fim: enviados=" + $g.SentCount + " recebidos=" + $g.RecvCount)
$path = Join-Path $PSScriptRoot "RESULTADO-SYNC.txt"
$log | Out-File -FilePath $path -Encoding ASCII
Write-Host ""
Write-Host "Fim. Companion de volta ao controle do jogo."
# v1.6.30: junta os registros num .zip so.
$zip = "LOGS-" + $(if ($g.SouHost) { "HOST" } else { "CONVIDADO" }) + "-" + (Get-Date).ToString("yyyyMMdd-HHmmss") + ".zip"
try {
    $itens = @("RESULTADO-SYNC.txt", "PULOS.txt", "FONTES.txt", "QUEBRADOS.txt", "GOLPES.txt", "MISSOES.txt", "VARIAVEIS.txt", "BATALHAS.txt", "NPCS.txt") | ForEach-Object { Join-Path $PSScriptRoot $_ } | Where-Object { Test-Path $_ }
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $za = [IO.Compression.ZipFile]::Open((Join-Path $PSScriptRoot $zip), "Create")
    try { foreach ($it in $itens) { $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($za, $it, (Split-Path $it -Leaf)) } } finally { $za.Dispose() }
    Write-Host ("Registros juntos em: " + $zip) -ForegroundColor Green
} catch { $zip = ""; $_ | Out-File -FilePath (Join-Path $PSScriptRoot "ERRO-ZIP.txt") -Encoding ASCII }
Set-Painel "fim" $zip
