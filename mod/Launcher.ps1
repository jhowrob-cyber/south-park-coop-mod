# Launcher do modo COOP. So a janela: quem trabalha e o GhostSync.ps1,
# que roda escondido e conversa por arquivos na pasta "painel".
$ErrorActionPreference = "Stop"
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
Add-Type 'using System;using System.Runtime.InteropServices;public static class JanelaJogo{[DllImport("user32.dll")]public static extern bool SetForegroundWindow(IntPtr h);[DllImport("user32.dll")]public static extern bool ShowWindow(IntPtr h,int c);[DllImport("user32.dll")]public static extern bool IsIconic(IntPtr h);}'
$aqui = $PSScriptRoot
$painel = Join-Path $aqui "painel"; $null = New-Item -ItemType Directory $painel -Force
$arqCfg = Join-Path $aqui "launcher.json"; $arqEstado = Join-Path $painel "ESTADO.json"; $arqSair = Join-Path $painel "SAIR"
$motor = Join-Path $aqui "GhostSync.ps1"
$pastaSave = Join-Path ([Environment]::GetFolderPath("MyDocuments")) "My Games\South Park - The Stick of Truth\save"

[xml]$x = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
 Title="South Park - Modo COOP" Width="1024" Height="576" WindowStyle="None" ResizeMode="CanMinimize" WindowStartupLocation="CenterScreen" Background="#17120E" FontFamily="Segoe UI" Foreground="#FFF8E8">
 <Window.Resources>
  <Style x:Key="Placa" TargetType="Button">
   <Setter Property="Cursor" Value="Hand"/><Setter Property="Foreground" Value="#FFF8E8"/><Setter Property="FontSize" Value="37"/><Setter Property="FontWeight" Value="Bold"/><Setter Property="FocusVisualStyle" Value="{x:Null}"/>
   <Setter Property="Template"><Setter.Value><ControlTemplate TargetType="Button">
    <Border x:Name="f" Background="#01000000" CornerRadius="6" BorderThickness="3" BorderBrush="Transparent"><ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/></Border>
    <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="f" Property="Background" Value="#38FFC24A"/></Trigger><Trigger Property="IsKeyboardFocused" Value="True"><Setter TargetName="f" Property="BorderBrush" Value="#FFF8E8"/></Trigger><Trigger Property="IsEnabled" Value="False"><Setter Property="Cursor" Value="Arrow"/></Trigger></ControlTemplate.Triggers>
   </ControlTemplate></Setter.Value></Setter>
  </Style>
  <Style x:Key="Linha" TargetType="TextBlock"><Setter Property="FontSize" Value="25"/><Setter Property="FontWeight" Value="SemiBold"/><Setter Property="Margin" Value="0,5"/><Setter Property="TextTrimming" Value="CharacterEllipsis"/></Style>
  <Style x:Key="Opcao" TargetType="Button" BasedOn="{StaticResource Placa}"><Setter Property="FontSize" Value="25"/><Setter Property="Height" Value="50"/><Setter Property="Background" Value="#5A3418"/><Setter Property="HorizontalContentAlignment" Value="Left"/></Style>
 </Window.Resources>
 <Viewbox><Canvas x:Name="Tela" Width="2048" Height="1152">
  <Rectangle x:Name="Luz" Canvas.Left="1553" Canvas.Top="281" Width="448" Height="94" Fill="#50FFB52E" Stroke="#FFD768" StrokeThickness="5" IsHitTestVisible="False"/>
  <Button x:Name="P0" Canvas.Left="1553" Canvas.Top="138" Width="448" Height="98" Style="{StaticResource Placa}" HorizontalContentAlignment="Stretch"/>
  <Button x:Name="P1" Canvas.Left="1553" Canvas.Top="281" Width="448" Height="94" Style="{StaticResource Placa}" HorizontalContentAlignment="Stretch"/>
  <Button x:Name="P2" Canvas.Left="1553" Canvas.Top="419" Width="448" Height="94" Style="{StaticResource Placa}" HorizontalContentAlignment="Stretch"/>
  <Button x:Name="P3" Canvas.Left="1553" Canvas.Top="557" Width="448" Height="94" Style="{StaticResource Placa}" HorizontalContentAlignment="Stretch"/>
  <Button x:Name="P4" Canvas.Left="1553" Canvas.Top="695" Width="448" Height="94" Style="{StaticResource Placa}" HorizontalContentAlignment="Stretch"/>
  <Button x:Name="Verde" Canvas.Left="530" Canvas.Top="1028" Width="902" Height="78" Style="{StaticResource Placa}"/>
  <Border x:Name="Aviso" Canvas.Left="522" Canvas.Top="920" Width="918" Background="#F017120E" BorderBrush="#FFC24A" BorderThickness="2" CornerRadius="10" Padding="24,14" Visibility="Collapsed"><TextBlock x:Name="AvisoTxt" FontSize="28" FontWeight="SemiBold" TextWrapping="Wrap" TextAlignment="Center"/></Border>
  <Border x:Name="Tag" Canvas.Left="1352" Canvas.Top="572" Background="#1A7A2E" BorderBrush="#BFF0B0" BorderThickness="2" CornerRadius="8" Padding="14,4" Visibility="Collapsed"><TextBlock Text="SEU AMIGO" FontSize="25" FontWeight="Bold"/></Border>
  <Border Canvas.Left="30" Canvas.Bottom="18" Width="462" Background="#E617120E" BorderBrush="#6B4A2C" BorderThickness="2" CornerRadius="14" Padding="24,16"><Grid>
   <StackPanel x:Name="CInicio"><TextBlock x:Name="MeuIp" Style="{StaticResource Linha}" Foreground="#FFD768"/><TextBlock Text="IP do OUTRO PC (Radmin)" Style="{StaticResource Linha}"/><TextBox x:Name="Ip" FontSize="29" Padding="10,6" Margin="0,4,0,10" MaxLength="15" Background="#FFF8E8" Foreground="#1D1410"/><TextBlock x:Name="OkJogo" Style="{StaticResource Linha}"/><TextBlock x:Name="OkSave" Style="{StaticResource Linha}"/></StackPanel>
   <StackPanel x:Name="CJogo" Visibility="Collapsed"><TextBlock Text="Acabou de acontecer" Style="{StaticResource Linha}"/><StackPanel x:Name="Eventos"/></StackPanel>
   <StackPanel x:Name="CConf" Visibility="Collapsed"><Button x:Name="BSave" Content="Copiar o save agora" Style="{StaticResource Opcao}"/><Button x:Name="BCopias" Content="Abrir pasta das cópias" Style="{StaticResource Opcao}"/><Button x:Name="BLogs" Content="Abrir pasta dos registros" Style="{StaticResource Opcao}"/><Button x:Name="BVolta" Content="Voltar" Style="{StaticResource Opcao}"/></StackPanel>
  </Grid></Border>
  <Button x:Name="BMin" Canvas.Left="1804" Canvas.Top="18" Width="66" Height="48" Style="{StaticResource Placa}" FontSize="26" Content="–" ToolTip="Minimizar"/>
  <Button x:Name="BFecha" Canvas.Left="1886" Canvas.Top="18" Width="66" Height="48" Style="{StaticResource Placa}" FontSize="26" Content="×" ToolTip="Fechar"/>
  <Rectangle Canvas.Left="1804" Canvas.Top="18" Width="66" Height="48" Stroke="White" StrokeThickness="3" Fill="#401C2733" IsHitTestVisible="False"/>
  <Rectangle Canvas.Left="1886" Canvas.Top="18" Width="66" Height="48" Stroke="White" StrokeThickness="3" Fill="#401C2733" IsHitTestVisible="False"/>
 </Canvas></Viewbox>
</Window>
"@
$win = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $x))
foreach ($n in $x.SelectNodes("//*[@*[local-name()='Name']]")) { $nm = $n.GetAttribute("Name", "http://schemas.microsoft.com/winfx/2006/xaml"); if ($nm -and $win.FindName($nm)) { Set-Variable ("ui" + $nm) $win.FindName($nm) } }
$bmp = New-Object Windows.Media.Imaging.BitmapImage; $bmp.BeginInit(); $bmp.CacheOption = "OnLoad"; $bmp.UriSource = [Uri](Join-Path $aqui "fundo.jpg"); $bmp.EndInit()
try { $win.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([Uri](Join-Path $aqui "icone.ico")) } catch {}
$uiTela.Background = New-Object Windows.Media.ImageBrush $bmp

$VERDE = "#8DF08A"; $AMARELO = "#FFD768"; $CREME = "#FFF8E8"; $ESCURO = "#3A1F08"
$placas = @($uiP0, $uiP1, $uiP2, $uiP3, $uiP4)
$script:papel = ""; $script:tela = "inicio"; $script:filho = $null; $script:saveOk = $false; $script:fechando = $false; $script:parando = $false
$script:rx = -1; $script:rxHora = [DateTime]::MinValue; $script:inicio = [DateTime]::MinValue; $script:garF = 0; $script:objF = 0; $script:vistos = 0; $script:linhas = @()

function Set-Placa($i, $icone, $texto, $valor, $cor = $VERDE) {
    $tinta = if ($i -eq 0) { $ESCURO } else { $CREME }
    $dp = New-Object Windows.Controls.DockPanel; $dp.Margin = "32,0,20,4"
    $a = New-Object Windows.Controls.TextBlock; $a.Text = $icone; $a.Width = 44; $a.FontFamily = "Segoe UI Symbol"; $a.FontWeight = "Normal"; $a.TextAlignment = "Center"; $a.Foreground = $tinta
    $b = New-Object Windows.Controls.TextBlock; $b.Text = $texto; $b.Margin = "20,0,0,0"; $b.Foreground = $tinta
    $c = New-Object Windows.Controls.TextBlock; $c.Text = $valor; $c.Foreground = $cor; $c.FontSize = 30; $c.VerticalAlignment = "Center"; $c.HorizontalAlignment = "Right"
    foreach ($e in $a, $b, $c) { $null = $dp.Children.Add($e) }
    $placas[$i].Content = $dp; [Windows.Automation.AutomationProperties]::SetName($placas[$i], ($texto + " " + $valor).Trim())
}
function Set-Aviso($t) { $uiAvisoTxt.Text = $t; $uiAviso.Visibility = $(if ($t) { "Visible" } else { "Collapsed" }) }
function Set-Check($el, $ok, $t) { $el.Text = $(if ($ok) { "✔ " } else { "✖ " }) + $t; $el.Foreground = $(if ($ok) { $VERDE } else { $AMARELO }) }
function Get-Jogo { Get-Process | Where-Object { $_.ProcessName -like "*Stick of Truth*" } | Select-Object -First 1 }
function Save-Config { try { [IO.File]::WriteAllText($arqCfg, (@{ ip = $uiIp.Text.Trim(); papel = $script:papel } | ConvertTo-Json)) } catch {} }
function Get-MeusIps { @(try { [Net.Dns]::GetHostAddresses([Net.Dns]::GetHostName()) | Where-Object { $_.AddressFamily -eq "InterNetwork" } | ForEach-Object { $_.ToString() } } catch {}) }
function Test-Ip($t) { $p = $null; return ($t -match '^\d{1,3}(\.\d{1,3}){3}$') -and [Net.IPAddress]::TryParse($t, [ref]$p) }

function Copy-Save {
    try {
        $s = @(Get-ChildItem $pastaSave -Filter *.sav -ErrorAction Stop); if (-not $s.Count) { return $false }
        $para = Join-Path $aqui ("saves-copias\" + (Get-Date).ToString("yyyyMMdd-HHmmss")); $null = New-Item -ItemType Directory $para -Force
        foreach ($f in $s) { Copy-Item -LiteralPath $f.FullName -Destination $para -ErrorAction Stop }
        return (@(Get-ChildItem $para -Filter *.sav).Count -eq $s.Count)
    } catch { return $false }
}
function Show-Jogo {
    $p = Get-Jogo
    if ($p) { $h = $p.MainWindowHandle; if ([JanelaJogo]::IsIconic($h)) { $null = [JanelaJogo]::ShowWindow($h, 9) }; $null = [JanelaJogo]::SetForegroundWindow($h) }
    else { try { Start-Process "steam://rungameid/213670"; Set-Aviso "Abrindo o jogo pela Steam. No menu principal, volte aqui e conecte ANTES de carregar o save." } catch { Set-Aviso "Não consegui abrir pela Steam. Abra o jogo do seu jeito e volte aqui." } }
}
function Update-Checks {
    Set-Check $uiOkJogo ([bool](Get-Jogo)) "Jogo aberto"
    Set-Check $uiOkSave $script:saveOk $(if ($script:saveOk) { "Cópia do save feita" } else { "Save: copio ao conectar" })
}
function Show-Inicio {
    $script:tela = "inicio"
    Set-Placa 0 "▶" "JOGAR" ""; Set-Placa 1 "★" "HOST" $(if ($script:papel -eq "S") { "✔" }); Set-Placa 2 "☻" "CONVIDADO" $(if ($script:papel -eq "N") { "✔" }); Set-Placa 3 "⚙" "CONFIGURAÇÕES" ""; Set-Placa 4 "↩" "SAIR" ""
    [Windows.Controls.Canvas]::SetTop($uiLuz, $(if ($script:papel -eq "S") { 281 } else { 419 })); $uiLuz.Visibility = $(if ($script:papel) { "Visible" } else { "Collapsed" })
    $uiVerde.Content = "CONECTAR COM MEU AMIGO"; $uiVerde.IsEnabled = $true; $uiTag.Visibility = "Collapsed"
    $uiCInicio.Visibility = "Visible"; $uiCJogo.Visibility = "Collapsed"; $uiCConf.Visibility = "Collapsed"; Update-Checks
}
function Add-Evento($t) {
    $script:linhas = @(@($t) + $script:linhas | Select-Object -First 4); $uiEventos.Children.Clear()
    foreach ($l in $script:linhas) { $b = New-Object Windows.Controls.TextBlock; $b.Style = $win.FindResource("Linha"); $b.Foreground = $VERDE; $b.Text = $l; $null = $uiEventos.Children.Add($b) }
}
$NOMES = @{ priestmaxi = "Padre Maxi"; jesus = "Jesus"; ms_cartman = "Mãe do Cartman"; kellyg = "Kelly Gardner"; scott_malkinson = "Scott Malkinson"; norm_dougie = "Dougie"; clyde_donovan = "Clyde"; mr_mackey = "Sr. Mackey"; mr_garrison = "Sr. Garrison" }
function Get-Frase($t) {
    if ($t -like "Amigo novo*") { $n = $t -replace '^.*: (amigo )?', ''; if ($NOMES[$n]) { return "Amigo novo: " + $NOMES[$n] }; $n = $n -replace '_', ' '; return "Amigo novo: " + (Get-Culture).TextInfo.ToTitleCase($n) }
    if ($t -like "Avancei*= FECHADA") { return "Missão terminada" }
    if ($t -like "Avancei*= ABERTA") { return "Missão nova" }
    if ($t -like "Avancei*") { return "Missão avançou com o host" }
    if ($t -like "*IGUAIS*") { return "Missões iguais de novo" }
    if ($t -like "*DIFERENTES*") { return "Missões diferentes" }
    return $t
}
function Start-Coop {
    Set-Aviso ""; $ip = $uiIp.Text.Trim()
    if (-not $script:papel) { Set-Aviso "Escolha nas placas: HOST em um PC e CONVIDADO no outro."; return }
    if (-not (Test-Ip $ip)) { Set-Aviso "Confira o IP do seu amigo. Ele aparece no Radmin do outro PC."; $null = $uiIp.Focus(); return }
    if ($ip -in (Get-MeusIps) -or $ip -like "127.*") { Set-Aviso "Esse IP é DESTE PC. Digite o IP que aparece como Seu IP no launcher do OUTRO PC."; $null = $uiIp.Focus(); $uiIp.SelectAll(); return }
    if (-not (Get-Jogo)) { Set-Aviso "O jogo está fechado. Clique em JOGAR, espere o menu principal e conecte antes de carregar o save."; return }
    Save-Config
    if (-not $script:saveOk) { $script:saveOk = Copy-Save; if (-not $script:saveOk) { Set-Aviso "Não consegui copiar o save. Salve no jogo antes de continuar jogando." } }
    foreach ($f in $arqEstado, $arqSair) { if (Test-Path $f) { Remove-Item $f -Force } }
    $script:rx = -1; $script:rxHora = [DateTime]::MinValue; $script:inicio = Get-Date; $script:garF = 0; $script:objF = 0; $script:vistos = 0; $script:linhas = @(); $script:parando = $false; $uiEventos.Children.Clear()
    # CreateNoWindow: roda sem criar janela nenhuma.
    $si = New-Object Diagnostics.ProcessStartInfo (Join-Path $PSHOME "powershell.exe"); $si.UseShellExecute = $false; $si.CreateNoWindow = $true; $si.WorkingDirectory = $aqui
    $si.Arguments = ('-NoProfile -ExecutionPolicy Bypass -File "{0}" -Painel "{1}" -Ip {2} -Papel {3} -Pai {4}' -f $motor, $painel, $ip, $script:papel, $PID)
    $script:filho = [Diagnostics.Process]::Start($si)
    $script:tela = "jogo"; $uiLuz.Visibility = "Collapsed"; $uiCInicio.Visibility = "Collapsed"; $uiCConf.Visibility = "Collapsed"; $uiCJogo.Visibility = "Visible"
    Set-Placa 0 "…" "CONECTANDO" ""; Set-Placa 1 "⚑" "MISSÕES" "..."; Set-Placa 2 "☻" "AMIGOS" "..."; Set-Placa 3 "⌂" "GARAGENS" "..."; Set-Placa 4 "↩" "PARAR COOP" ""
    $uiVerde.Content = "PROCURANDO O JOGO..."; $uiVerde.IsEnabled = $false
}
# Nunca mata o processo: ele precisa devolver o jogo ao normal antes de sair.
function Stop-Coop { $script:parando = $true; try { [IO.File]::WriteAllText($arqSair, "") } catch {}; $uiVerde.Content = "PARANDO..."; $uiVerde.IsEnabled = $false }
$ERROS = @{ jogo = "O jogo está fechado. Clique em JOGAR, espere o menu principal e conecte."; abrir = "Não consegui ler o jogo. Feche o launcher e abra de novo."; mundo = "Não achei seu personagem. Entre no mundo, fora de menu e cena, com o Butters no grupo, e conecte de novo."; ip = "Confira o IP do seu amigo."; meuip = "Esse IP é DESTE PC. Digite o IP do OUTRO PC."; papel = "Escolha HOST ou CONVIDADO." }

function Update-Tela {
    if ($script:tela -eq "inicio") { Update-Checks; return }
    $e = $null; try { $e = [IO.File]::ReadAllText($arqEstado) | ConvertFrom-Json } catch {}
    if ($script:filho -and $script:filho.HasExited) {
        $script:filho = $null; $pediu = $script:parando; Show-Inicio
        if ($e -and $e.estado -eq "fim" -and $e.msg) { $zp = Join-Path $aqui $e.msg; if (Test-Path $zp) { Start-Process explorer.exe ('/select,"' + $zp + '"') } }
        if ($script:fechando) { $win.Close(); return }
        if ($e -and $e.estado -eq "erro") { Set-Aviso $ERROS[[string]$e.msg] }
        elseif ($pediu) { Set-Aviso ("Coop parado." + $(if ($e.msg) { " Registros prontos: " + $e.msg })) }
        elseif (-not (Get-Jogo)) { Set-Aviso ("O jogo fechou, então parei o coop." + $(if ($e.msg) { " Registros prontos: " + $e.msg })) }
        else { Set-Aviso "O coop parou sozinho. Tente conectar de novo; se repetir, use o GHOST-SYNC.bat para ver o motivo." }
        return
    }
    if (-not $script:parando -and $e -and $e.estado -eq "procurando" -and $e.msg -eq "carregue") { $script:inicio = Get-Date; $uiVerde.Content = "AGORA CARREGUE O SAVE"; Set-Placa 0 "…" "ESPERANDO" "o save"; Set-Aviso "Tudo pronto. Agora vá no jogo e carregue o save, com o Butters no grupo." }
    if ($script:parando -or -not $e -or $e.estado -ne "jogando") { return }
    if ($e.recebidos -ne $script:rx) { if ($e.recebidos -gt 0) { $script:rxHora = Get-Date }; $script:rx = $e.recebidos }
    $on = ((Get-Date) - $script:rxHora).TotalSeconds -lt 6
    if ($on) { Set-Placa 0 "✔" "CONECTADO" "" } else { Set-Placa 0 "…" "ESPERANDO" "" }
    $uiVerde.Content = $(if ($on) { "JOGANDO JUNTOS!" } else { "ESPERANDO SEU AMIGO..." })
    $uiTag.Visibility = $(if ($on -and $e.minhaArea -eq $e.areaDele) { "Visible" } else { "Collapsed" })
    if ($e.missoes -eq "IGUAIS") { Set-Placa 1 "⚑" "MISSÕES" "iguais" } elseif ($e.missoes -like "DIF*") { Set-Placa 1 "⚑" "MISSÕES" "diferentes" $AMARELO } else { Set-Placa 1 "⚑" "MISSÕES" "..." }
    if ($e.amigosLa -gt 0) { Set-Placa 2 "☻" "AMIGOS" ("" + $e.amigosAqui + " e " + $e.amigosLa) $(if ($e.amigosAqui -eq $e.amigosLa) { $VERDE } else { $AMARELO }) } else { Set-Placa 2 "☻" "AMIGOS" "..." }
    if ($e.garagens) { Set-Placa 3 "⌂" "GARAGENS" "ligado" } else { Set-Placa 3 "⌂" "GARAGENS" "desligado" $AMARELO }
    if ($on -and $e.souHost -and $e.outroHost) { Set-Aviso "Os dois PCs estão como HOST. Pare em um deles e escolha CONVIDADO." }
    elseif ($on -and $e.missoes -ne "esperando" -and -not $e.souHost -and -not $e.outroHost) { Set-Aviso "Os dois PCs estão como CONVIDADO. Pare em um deles e escolha HOST." }
    elseif (-not $on -and ((Get-Date) - $script:inicio).TotalSeconds -gt 25) { Set-Aviso "Nada chegou do outro PC. Confira se o Radmin está ligado nos dois, o IP, e se seu amigo já conectou." }
    elseif ($on -and $e.amigosAqui -gt $e.amigosLa -and ($sd = @($e.eventos) -like "*SAVE DIFERENTE*" | Select-Object -Last 1)) { Set-Aviso ([string]$sd).Split("|", 2)[1] }
    else { Set-Aviso "" }
    $todos = @($e.eventos); if ($todos.Count -and $todos[-1] -ne $script:vistos) { $i = [Array]::LastIndexOf($todos, $script:vistos); for ($k = $i + 1; $k -lt $todos.Count; $k++) { $p = ([string]$todos[$k]).Split("|", 2); Add-Evento ($p[0] + "  " + (Get-Frase $p[1])) }; $script:vistos = $todos[-1] }
    $h = (Get-Date).ToString("HH:mm") + "  "
    if ($e.garagensFeitas -gt $script:garF) { Add-Evento ($h + "Garagem igual ao amigo") }; $script:garF = $e.garagensFeitas
    if ($e.objetosFeitos -gt $script:objF) { Add-Evento ($h + "Objeto quebrado junto") }; $script:objF = $e.objetosFeitos
}

$uiP0.Add_Click({ Show-Jogo })
$uiP1.Add_Click({ if ($script:tela -eq "inicio") { $script:papel = "S"; Save-Config; Show-Inicio } })
$uiP2.Add_Click({ if ($script:tela -eq "inicio") { $script:papel = "N"; Save-Config; Show-Inicio } })
$uiP3.Add_Click({ if ($script:tela -eq "inicio") { $uiCInicio.Visibility = "Collapsed"; $uiCConf.Visibility = "Visible" } })
$uiP4.Add_Click({ if ($script:tela -eq "inicio") { $win.Close() } else { Stop-Coop } })
$uiVerde.Add_Click({ if ($script:tela -eq "inicio") { Start-Coop } })
$uiIp.Add_KeyDown({ if ($_.Key -eq "Return") { Start-Coop } })
$uiBSave.Add_Click({ $script:saveOk = Copy-Save; Set-Aviso $(if ($script:saveOk) { "Save copiado." } else { "Não achei nenhum save para copiar." }); Update-Checks })
$uiBCopias.Add_Click({ $p = Join-Path $aqui "saves-copias"; $null = New-Item -ItemType Directory $p -Force; Start-Process explorer.exe ('"' + $p + '"') })
$uiBLogs.Add_Click({ Start-Process explorer.exe ('"' + $aqui + '"') })
$uiBVolta.Add_Click({ $uiCConf.Visibility = "Collapsed"; $uiCInicio.Visibility = "Visible" })
$uiBMin.Add_Click({ $win.WindowState = "Minimized" })
$uiBFecha.Add_Click({ $win.Close() })
$uiTela.Add_MouseLeftButtonDown({ if ($_.ButtonState -eq "Pressed") { try { $win.DragMove() } catch {} } })
$win.Add_Closing({ if ($script:filho -and -not $script:filho.HasExited) { $_.Cancel = $true; $script:fechando = $true; if (-not $script:parando) { Stop-Coop } } })

try { $cfg = [IO.File]::ReadAllText($arqCfg) | ConvertFrom-Json; $uiIp.Text = [string]$cfg.ip; if ($cfg.papel -in "S", "N") { $script:papel = $cfg.papel } } catch {}
$rad = Get-MeusIps | Where-Object { $_ -like "26.*" } | Select-Object -First 1
$uiMeuIp.Text = $(if ($rad) { "Seu IP: " + $rad } else { "Seu IP: ligue o Radmin" })
Show-Inicio
$relogio = New-Object Windows.Threading.DispatcherTimer; $relogio.Interval = [TimeSpan]::FromMilliseconds(500); $relogio.Add_Tick({ Update-Tela }); $relogio.Start()
$null = $win.ShowDialog()
$relogio.Stop()