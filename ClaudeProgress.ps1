<#
  Claude Progress - a small always-on-top window that shows what Claude Code is doing,
  step by step, how long it has been running and roughly how long is left.
  Every chat that is working gets its own card.

  It reads %USERPROFILE%\.claude-progress\state.json, which hook.js keeps up to date.

  ClaudeProgress.ps1                  normal mode
  ClaudeProgress.ps1 -Demo            plays two fake chats so you can see it work
  ClaudeProgress.ps1 -SelfTest        builds the window in every theme and exits
  ClaudeProgress.ps1 -Theme DADA      start in a theme (Normal, DADA, REN)

  Estimates never stall at 99%: when a step runs past its estimate, the estimate is
  raised (the bar drops back), the extra time is added to that step, and a notice says so.
  Click the gear (or start Claude Progress from the Start menu) for Settings; Ctrl + scroll resizes it.
#>
param([switch]$Demo, [switch]$SelfTest, [string]$Theme, [string]$Snapshot, [string]$Mode, [switch]$StylePreviews, [switch]$Settings, [switch]$ChooseStyle)
# -Settings: open the Settings window (Start menu > Claude Progress), in the running copy if there is
#   one. -ChooseStyle is the older name for it. Starts without it (sign-in, Claude) stay quiet.
# -Snapshot <folder>: renders the window in each theme, with sample activity, to PNG files there.
#   Add -StylePreviews to render the style picker's previews instead (style-<style>-<theme>.png).

$ErrorActionPreference = 'Stop'
if ($ChooseStyle) { $Settings = [switch]$true }
# Any error that would stop the app is written to %USERPROFILE%\.claude-progress\window-errors.log first.
trap {
  try {
    $d = Join-Path $env:USERPROFILE '.claude-progress'; New-Item -ItemType Directory -Force -Path $d | Out-Null
    Add-Content -Path (Join-Path $d 'window-errors.log') -Value "$(Get-Date -Format s) STOPPED: $($_.Exception.Message) @ line $($_.InvocationInfo.ScriptLineNumber)"
    # Stopped by an error (not closed by you): leave a note so Claude's next step brings it back
    # (hook.js; once per crash, at most 3 times an hour: tries and the last restart are kept for an hour).
    # (Only the copy that is the window: a second copy failing before it hands over isn't a crash.)
    if (-not $Demo -and -not $SelfTest -and -not $Snapshot -and $owned) {
      $cf = Join-Path $d 'crashed'; $tries = 0; $launched = $null
      try { $c0 = [IO.File]::ReadAllText($cf) | ConvertFrom-Json; if (([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - [double]$c0.at) -lt 3600000) { $tries = [int]$c0.tries; $launched = $c0.launchedAt } } catch {}
      $note = @{ at = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds(); tries = $tries }; if ($launched) { $note.launchedAt = $launched }
      [IO.File]::WriteAllText($cf, ($note | ConvertTo-Json -Compress))
    }
  } catch {}
  break
}
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
# Lets the window hand unused memory back to Windows (see Performance modes).
Add-Type -Namespace ClaudeProgress -Name Mem -MemberDefinition '[DllImport("psapi.dll")] public static extern bool EmptyWorkingSet(System.IntPtr hProcess);'
<# Last words: if the process ends any way other than Exit (its console closed, logoff, shutdown, an error on
   another thread), write why to window-errors.log. C#, so it runs on any thread, even with no PowerShell
   runspace; a failure to log is swallowed, so logging can never be the thing that crashes it. #>
try {
  Add-Type -Namespace ClaudeProgress -Name Last -MemberDefinition @'
static string F = System.IO.Path.Combine(System.Environment.GetEnvironmentVariable("USERPROFILE"), @".claude-progress\window-errors.log");
public static void W(string m) { try { System.IO.File.AppendAllText(F, System.DateTime.Now.ToString("s") + " " + m + System.Environment.NewLine); } catch {} }
public delegate bool H(int t);
static H h = t => { W("ENDED by console event " + t + " (0 Ctrl+C, 2 console closed, 5 logoff, 6 shutdown)"); return false; };
[System.Runtime.InteropServices.DllImport("kernel32.dll")] static extern bool SetConsoleCtrlHandler(H h, bool add);
public static void Hook() {
  try { SetConsoleCtrlHandler(h, true); } catch {}
  System.AppDomain.CurrentDomain.UnhandledException += (s, e) => W("FATAL (other thread): " + e.ExceptionObject);
  System.Threading.Tasks.TaskScheduler.UnobservedTaskException += (s, e) => { W("task: " + e.Exception.Message); e.SetObserved(); };
}
'@
  if (-not $Demo -and -not $SelfTest -and -not $Snapshot) { [ClaudeProgress.Last]::Hook() }
} catch {}

# Performance modes (Settings > Performance).
#   fps: animation frame rate   refresh: how often state.json is read (ms)
#   anim: smooth motion on/off  glow: outer glow on/off   trim: free unused memory every N seconds (0 = never)
$modes = [ordered]@{
  Saver   = @{ fps = 20; refresh = 1500; anim = $false; glow = $false; trim = 20 }
  Neutral = @{ fps = 40; refresh = 500;  anim = $true;  glow = $true;  trim = 120 }
  Full    = @{ fps = 60; refresh = 500;  anim = $true;  glow = $true;  trim = 0 }   # (the bars glide between refreshes, so 500 ms looks the same and leaves the animations more time)
}
$script:perf = $modes.Neutral

$root = Join-Path $env:USERPROFILE '.claude-progress'
$dataDir = if ($Demo) { Join-Path $root 'demo' } else { $root }
New-Item -ItemType Directory -Force -Path $dataDir | Out-Null
$stateFile = Join-Path $dataDir 'state.json'
$prefsFile = Join-Path $root 'window.json'

# Only one copy in normal mode.
#  - If another copy is still closing (you chose Exit a moment ago), wait for it, then start.
#  - If another copy is running, ask it to show itself (it may be hidden while Claude is idle), then quit.
#    With -Settings, ask it to open the Settings window instead, and let it come to the front
#    (you started this from the Start menu, so the picker may take the keyboard).
$script:showSignal = $null; $script:styleSignal = $null
if (-not $Demo -and -not $SelfTest -and -not $Snapshot) {
  $created = $false
  $script:showSignal = New-Object System.Threading.EventWaitHandle($false, 'AutoReset', 'Local\ClaudeProgressShow')
  $script:styleSignal = New-Object System.Threading.EventWaitHandle($false, 'AutoReset', 'Local\ClaudeProgressSettings')
  $script:mutex = New-Object System.Threading.Mutex($false, 'Local\ClaudeProgressWindow')
  $owned = $false
  try {
    $owned = $script:mutex.WaitOne(0)
    if (-not $owned) {
      if ($Settings) {
        try {
          Add-Type -Namespace ClaudeProgress -Name Fg -MemberDefinition '[DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int dwProcessId);'
          [void][ClaudeProgress.Fg]::AllowSetForegroundWindow(-1)   # ASFW_ANY
        } catch {}
        [void]$script:styleSignal.Set()         # a running copy opens Settings
      } else { [void]$script:showSignal.Set() } # a running copy shows itself right away
      $owned = $script:mutex.WaitOne(5000)      # or, if it was closing, we take over once it's gone
    }
  } catch [System.Threading.AbandonedMutexException] {
    $owned = $true   <# the last copy was closed abruptly #>
    try { [ClaudeProgress.Last]::W('started after the last copy ended without closing (killed, or its console closed)') } catch {}
  }
  if (-not $owned) { exit 0 }
}

# ---------- themes ----------
# ui:   colours of the window itself (bg1 -> bg2 is the background gradient, glow is the outer light)
# cats: colours of the step categories, tuned to sit well on that background
$themes = [ordered]@{
  Normal = @{
    badge = $null
    ui = @{
      bg1 = '#F5242220'; bg2 = '#F51A1816'; border = '#33FFFFFF'; glow = '#000000'; glowOpacity = 0.45
      card = '#14FFFFFF'; cardBorder = '#1FFFFFFF'; track = '#2EFFFFFF'; divider = '#22FFFFFF'
      text = '#FFFFFF'; sub = '#C8C3BC'; muted = '#8C867E'
      accent = '#D97757'; done = '#7FB77E'; noticeBg = '#33E5B94E'; noticeText = '#F2D58A'; fail = '#E06C6C'
      wait = '#E5B94E'; waitBg = '#40E5B94E'; failBg = '#2EE06C6C'; failText = '#F59B9B'
    }
    cats = @{ read = '#6FB3D2'; edit = '#7FB77E'; run = '#E5B94E'; render = '#D97757'; web = '#B48EDB'; agent = '#E58FB4'; other = '#9AA0A6'; think = '#756F66' }
  }
  DADA = @{
    badge = 'DADA'
    ui = @{
      bg1 = '#F72A1747'; bg2 = '#F7130A26'; border = '#66B98BFF'; glow = '#A66BFF'; glowOpacity = 0.55
      card = '#1AC9A2FF'; cardBorder = '#38C9A2FF'; track = '#2ED9C2FF'; divider = '#33C9A2FF'
      text = '#FFFFFF'; sub = '#E0D2FA'; muted = '#A592C9'
      accent = '#C38BFF'; done = '#9BE8C0'; noticeBg = '#33FF8FD8'; noticeText = '#FFC9EE'; fail = '#FF7A9C'
      wait = '#FFD37A'; waitBg = '#40FFD37A'; failBg = '#2EFF7A9C'; failText = '#FF9AB4'
    }
    cats = @{ read = '#8EC5FF'; edit = '#9BE8C0'; run = '#FFD37A'; render = '#FF8FD8'; web = '#C9A2FF'; agent = '#FF9E7A'; other = '#B8B0D4'; think = '#7A68A8' }
  }
  Ren = @{
    badge = 'REN'
    ui = @{
      bg1 = '#F7102540'; bg2 = '#F7070F22'; border = '#665CBDFF'; glow = '#3AA8FF'; glowOpacity = 0.55
      card = '#1A5CBDFF'; cardBorder = '#385CBDFF'; track = '#2EA8D8FF'; divider = '#335CBDFF'
      text = '#FFFFFF'; sub = '#CCE0F5'; muted = '#7FA0C4'
      accent = '#4FB8FF'; done = '#7FE3C4'; noticeBg = '#3348C6FF'; noticeText = '#BFE8FF'; fail = '#FF8A8A'
      wait = '#FFD580'; waitBg = '#40FFD580'; failBg = '#2EFF8A8A'; failText = '#FF8A8A'
    }
    cats = @{ read = '#7FD8FF'; edit = '#7FE3C4'; run = '#FFD580'; render = '#FF9F7A'; web = '#A9B8FF'; agent = '#F0A6D8'; other = '#A8B8CC'; think = '#5578A8' }
  }
}
$catNames = [ordered]@{ read = 'Reading'; edit = 'Editing'; run = 'Running'; render = 'Rendering'; web = 'Web'; agent = 'Agent'; other = 'Other'; think = 'Thinking' }

[xml]$windowXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude Progress" SizeToContent="WidthAndHeight"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent"
        Topmost="True" ShowInTaskbar="False" ResizeMode="NoResize">
  <!-- Fixed width: the window keeps its right edge when minimized (the empty part is click-through). -->
  <Grid Margin="14" Width="440" VerticalAlignment="Top">
    <Grid.LayoutTransform>
      <ScaleTransform x:Name="Zoom" ScaleX="1" ScaleY="1"/>
    </Grid.LayoutTransform>
    <Grid.Resources>
      <!-- Tabular numbers: every digit is the same width, so counting timers and percentages never wobble. -->
      <Style TargetType="TextBlock">
        <Setter Property="Typography.NumeralAlignment" Value="Tabular"/>
      </Style>
    </Grid.Resources>
    <!-- The glow lives on its own static layer, cached as a bitmap, so animating content never re-blurs it. -->
    <Border x:Name="GlowLayer" CornerRadius="14" Background="{DynamicResource ShellBg}" Margin="1"
            HorizontalAlignment="Right" Width="{Binding ActualWidth, ElementName=Shell}">
      <Border.CacheMode><BitmapCache/></Border.CacheMode>
      <Border.Effect>
        <DropShadowEffect x:Name="Glow" BlurRadius="22" ShadowDepth="0" Opacity="0.5" Color="Black"/>
      </Border.Effect>
    </Border>
    <!-- Anchored right: minimizing shrinks the window toward its minimize button. -->
    <Border x:Name="Shell" Width="440" HorizontalAlignment="Right" CornerRadius="14" Background="{DynamicResource ShellBg}" BorderBrush="{DynamicResource ShellBorder}" BorderThickness="1" Padding="14,12">
      <Border.ContextMenu>
        <ContextMenu>
          <MenuItem x:Name="MenuStyle" Header="Settings..." FontWeight="SemiBold"/>
          <Separator/>
          <MenuItem Header="Theme">
            <MenuItem x:Name="ThemeNormal" Header="Normal" IsCheckable="True"/>
            <MenuItem x:Name="ThemeDADA" Header="DADA  (purple)" IsCheckable="True"/>
            <MenuItem x:Name="ThemeRen" Header="REN  (blue)" IsCheckable="True"/>
          </MenuItem>
          <MenuItem Header="Performance">
            <MenuItem x:Name="ModeSaver" Header="Saver  (least CPU and memory, no animation)" IsCheckable="True"/>
            <MenuItem x:Name="ModeNeutral" Header="Neutral  (smooth and light)" IsCheckable="True"/>
            <MenuItem x:Name="ModeFull" Header="Full power  (smoothest, 60 fps)" IsCheckable="True"/>
          </MenuItem>
          <MenuItem Header="Size (or Ctrl + scroll)">
            <MenuItem x:Name="Size75" Header="Small" IsCheckable="True"/>
            <MenuItem x:Name="Size100" Header="Medium" IsCheckable="True"/>
            <MenuItem x:Name="Size125" Header="Large" IsCheckable="True"/>
            <MenuItem x:Name="Size150" Header="Extra large" IsCheckable="True"/>
          </MenuItem>
          <Separator/>
          <MenuItem x:Name="MenuMini" Header="Minimize  (or double-click)" IsCheckable="True"/>
          <MenuItem x:Name="MenuDetails" Header="Show activity details" IsCheckable="True"/>
          <MenuItem x:Name="MenuProgressOnly" Header="Show only progress" IsCheckable="True"/>
          <MenuItem x:Name="MenuChats" Header="Show regular Claude chats" IsCheckable="True"/>
          <MenuItem x:Name="MenuHideIdle" Header="Hide when Claude is idle" IsCheckable="True"/>
          <MenuItem x:Name="MenuSound" Header="Play sounds" IsCheckable="True"/>
          <Separator/>
          <MenuItem x:Name="MenuReset" Header="Move to bottom-right corner"/>
          <MenuItem x:Name="MenuExit" Header="Exit"/>
        </ContextMenu>
      </Border.ContextMenu>
      <StackPanel>
        <DockPanel LastChildFill="True">
          <Ellipse x:Name="Dot" Width="9" Height="9" Fill="{DynamicResource Done}" Margin="0,0,8,0" VerticalAlignment="Center" DockPanel.Dock="Left"/>
          <!-- 24px target with a soft hover highlight. -->
          <Border x:Name="MinHit" DockPanel.Dock="Right" Width="24" Height="24" CornerRadius="6" Margin="6,-4,-6,-4" VerticalAlignment="Center" Cursor="Hand" ToolTip="Minimize" Background="Transparent">
            <Grid>
              <Border x:Name="MinHover" CornerRadius="6" Background="{DynamicResource Track}" Opacity="0"/>
              <TextBlock x:Name="MinBtn" Text="&#xE921;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
          </Border>
          <!-- Settings: opens the Settings window. A real button, so Narrator and Tab find it. -->
          <Button x:Name="GearBtn" DockPanel.Dock="Right" Width="24" Height="24" Margin="4,-4,0,-4" VerticalAlignment="Center" Cursor="Hand"
                  ToolTip="Settings (also in Start menu &gt; Claude Progress)" AutomationProperties.Name="Settings" TabIndex="0">
            <!-- The ring shows for keyboard focus only (WPF hides focus visuals after a mouse click). -->
            <Button.FocusVisualStyle>
              <Style>
                <Setter Property="Control.Template">
                  <Setter.Value>
                    <ControlTemplate><Border CornerRadius="7" BorderThickness="2" BorderBrush="{DynamicResource Accent}"/></ControlTemplate>
                  </Setter.Value>
                </Setter>
              </Style>
            </Button.FocusVisualStyle>
            <Button.Template>
              <ControlTemplate TargetType="Button">
                <Grid Background="Transparent">
                  <Border x:Name="Hover" CornerRadius="6" Background="{DynamicResource Track}" Opacity="0"/>
                  <TextBlock x:Name="Glyph" Text="&#xE713;" FontFamily="Segoe MDL2 Assets" FontSize="12" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="Glyph" Property="Foreground" Value="{DynamicResource TextMain}"/>
                    <Trigger.EnterActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="Hover" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.15"/></Storyboard></BeginStoryboard></Trigger.EnterActions>
                    <Trigger.ExitActions><BeginStoryboard><Storyboard><DoubleAnimation Storyboard.TargetName="Hover" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.15"/></Storyboard></BeginStoryboard></Trigger.ExitActions>
                  </Trigger>
                  <Trigger Property="IsPressed" Value="True"><Setter TargetName="Glyph" Property="Opacity" Value="0.7"/></Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </Button.Template>
          </Button>
          <Border x:Name="Badge" DockPanel.Dock="Right" CornerRadius="8" Padding="8,1" Margin="8,0,0,0" VerticalAlignment="Center" Background="{DynamicResource BadgeBg}" BorderBrush="{DynamicResource Accent}" BorderThickness="1">
            <TextBlock x:Name="BadgeText" Foreground="{DynamicResource Accent}" FontFamily="Segoe UI" FontSize="10" FontWeight="Bold"/>
          </Border>
          <TextBlock x:Name="Count" DockPanel.Dock="Right" Typography.NumeralAlignment="Tabular" Foreground="{DynamicResource TextMuted}" FontFamily="Segoe UI" FontSize="11" VerticalAlignment="Center"/>
          <!-- Minimized with a note showing: dismiss it (next to the note, away from the window buttons). -->
          <Button x:Name="NoticeX" DockPanel.Dock="Right" Width="24" Height="24" Margin="2,-4,4,-4" VerticalAlignment="Center" Cursor="Hand" Visibility="Collapsed"
                  ToolTip="Dismiss note" AutomationProperties.Name="Dismiss note" Focusable="False">
            <Button.Template>
              <ControlTemplate TargetType="Button">
                <Grid Background="Transparent">
                  <Border x:Name="Hover" CornerRadius="6" Background="{DynamicResource Track}" Opacity="0"/>
                  <TextBlock x:Name="Glyph" Text="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="10" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
                <ControlTemplate.Triggers>
                  <Trigger Property="IsMouseOver" Value="True">
                    <Setter TargetName="Glyph" Property="Foreground" Value="{DynamicResource TextMain}"/>
                    <Setter TargetName="Hover" Property="Opacity" Value="1"/>
                  </Trigger>
                </ControlTemplate.Triggers>
              </ControlTemplate>
            </Button.Template>
          </Button>
          <TextBlock x:Name="Title" Foreground="{DynamicResource TextMain}" FontFamily="Segoe UI" FontSize="13" FontWeight="SemiBold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
        </DockPanel>
        <!-- Shown only when minimized: the first working chat's whole-job progress. -->
        <Border x:Name="MiniTrack" Height="5" CornerRadius="2.5" Margin="0,9,0,1" Background="{DynamicResource Track}" Visibility="Collapsed">
          <Border x:Name="MiniFill" CornerRadius="2.5" HorizontalAlignment="Left" Width="0" Background="{DynamicResource Accent}"/>
        </Border>
        <!-- Notes: a long job that ended (or failed) while you were away; they stay until dismissed. -->
        <StackPanel x:Name="NoticeBox" Margin="0,10,0,-4" Visibility="Collapsed">
          <StackPanel x:Name="Notices"/>
          <StackPanel x:Name="NoticeMore" Orientation="Horizontal" Visibility="Collapsed" Margin="0,-4,0,2">
            <Border x:Name="NoticeShowMore" Cursor="Hand" Background="Transparent" MinHeight="24" Padding="2,0">
              <TextBlock x:Name="NoticeShowMoreText" FontFamily="Segoe UI" FontSize="11.5" Foreground="{DynamicResource TextSub}" VerticalAlignment="Center"/>
            </Border>
            <TextBlock x:Name="NoticeMoreSep" Text="·" Margin="6,0" FontFamily="Segoe UI" FontSize="11.5" Foreground="{DynamicResource TextMuted}" VerticalAlignment="Center"/>
            <Border x:Name="NoticeClear" Cursor="Hand" Background="Transparent" MinHeight="24" Padding="2,0">
              <TextBlock x:Name="NoticeClearText" FontFamily="Segoe UI" FontSize="11.5" Foreground="{DynamicResource TextSub}" VerticalAlignment="Center"/>
            </Border>
          </StackPanel>
        </StackPanel>
        <StackPanel x:Name="Sessions"/>
        <WrapPanel x:Name="Legend" Margin="0,8,0,0"/>
      </StackPanel>
    </Border>
  </Grid>
</Window>
'@

# One card per chat. Colours come from the window's theme resources.
$cardXaml = @'
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        CornerRadius="10" Background="{DynamicResource CardBg}" BorderBrush="{DynamicResource CardBorder}" BorderThickness="1" Padding="12,10" Margin="0,10,0,0">
  <StackPanel>
    <DockPanel LastChildFill="True">
      <Ellipse x:Name="Dot" Width="7" Height="7" Fill="{DynamicResource Accent}" Margin="0,0,7,0" VerticalAlignment="Center" DockPanel.Dock="Left"/>
      <TextBlock x:Name="Clock" DockPanel.Dock="Right" Typography.NumeralAlignment="Tabular" MinWidth="46" TextAlignment="Right" Foreground="{DynamicResource TextMain}" FontFamily="Segoe UI" FontSize="12.5" FontWeight="SemiBold" VerticalAlignment="Center" Margin="8,0,0,0"/>
      <TextBlock x:Name="Chat" Foreground="{DynamicResource TextSub}" FontFamily="Segoe UI" FontSize="11.5" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
    </DockPanel>

    <StackPanel x:Name="NowPanel" Margin="0,8,0,0">
      <TextBlock x:Name="NowLabel" Foreground="{DynamicResource TextMain}" FontFamily="Segoe UI" FontSize="15" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
      <TextBlock x:Name="NowDetail" Foreground="{DynamicResource TextMuted}" FontFamily="Consolas" FontSize="11.5" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>
    </StackPanel>

    <StackPanel x:Name="JobPanel" Margin="0,9,0,0">
      <DockPanel x:Name="JobHead">
        <TextBlock x:Name="TurnPct" DockPanel.Dock="Right" Typography.NumeralAlignment="Tabular" MinWidth="34" TextAlignment="Right" Foreground="{DynamicResource TextMain}" FontFamily="Segoe UI" FontSize="11" FontWeight="SemiBold"/>
        <TextBlock Text="WHOLE JOB" Foreground="{DynamicResource TextMuted}" FontFamily="Segoe UI" FontSize="10" FontWeight="SemiBold"/>
      </DockPanel>
      <Border x:Name="JobBar" CornerRadius="5" Background="{DynamicResource Track}" Height="12" Margin="0,4,0,0">
        <Border.LayoutTransform><ScaleTransform x:Name="JobBarScale" ScaleX="1" ScaleY="1"/></Border.LayoutTransform>
        <Canvas x:Name="Seg" Height="12"/>
      </Border>
      <TextBlock x:Name="TurnText" Typography.NumeralAlignment="Tabular" LineHeight="17" LineStackingStrategy="BlockLineHeight" Foreground="{DynamicResource TextSub}" FontFamily="Segoe UI" FontSize="11.5" Margin="0,5,0,0" TextWrapping="Wrap"/>
    </StackPanel>

    <StackPanel x:Name="TeamPanel" Margin="0,11,0,0" Visibility="Collapsed">
      <TextBlock x:Name="TeamHead" Text="TEAM" Foreground="{DynamicResource TextMuted}" FontFamily="Segoe UI" FontSize="10" FontWeight="SemiBold"/>
      <StackPanel x:Name="Team" Margin="0,6,0,0"/>
    </StackPanel>

    <!-- Commands Claude started in the background (a render, a build): live until they exit. -->
    <StackPanel x:Name="BgPanel" Margin="0,11,0,0" Visibility="Collapsed">
      <TextBlock x:Name="BgHead" Text="IN THE BACKGROUND" Foreground="{DynamicResource TextMuted}" FontFamily="Segoe UI" FontSize="10" FontWeight="SemiBold"/>
      <StackPanel x:Name="Bg" Margin="0,5,0,0"/>
    </StackPanel>

    <StackPanel x:Name="StepPanel" Margin="0,9,0,0">
      <DockPanel>
        <TextBlock x:Name="StepPct" DockPanel.Dock="Right" Typography.NumeralAlignment="Tabular" MinWidth="34" TextAlignment="Right" Foreground="{DynamicResource TextMain}" FontFamily="Segoe UI" FontSize="11" FontWeight="SemiBold"/>
        <TextBlock x:Name="StepHead" Text="THIS STEP" Foreground="{DynamicResource TextMuted}" FontFamily="Segoe UI" FontSize="10" FontWeight="SemiBold"/>
      </DockPanel>
      <Border x:Name="StepTrack" CornerRadius="3.5" Background="{DynamicResource Track}" Height="7" Margin="0,4,0,0">
        <Border x:Name="StepFill" CornerRadius="3.5" HorizontalAlignment="Left" Width="0"/>
      </Border>
      <TextBlock x:Name="StepText" Typography.NumeralAlignment="Tabular" LineHeight="17" LineStackingStrategy="BlockLineHeight" Foreground="{DynamicResource TextSub}" FontFamily="Segoe UI" FontSize="11.5" Margin="0,4,0,0" TextWrapping="Wrap"/>
    </StackPanel>

    <Border x:Name="Notice" CornerRadius="7" Background="{DynamicResource NoticeBg}" Padding="8,5" Margin="0,8,0,0" Visibility="Collapsed">
      <TextBlock x:Name="NoticeText" LineHeight="17" LineStackingStrategy="BlockLineHeight" Foreground="{DynamicResource NoticeText}" FontFamily="Segoe UI" FontSize="11.5" TextWrapping="Wrap"/>
    </Border>

    <StackPanel x:Name="DetailPanel" Margin="0,10,0,0">
      <Border Height="1" Background="{DynamicResource Divider}" Margin="0,0,0,7"/>
      <TextBlock Text="ACTIVITY" Foreground="{DynamicResource TextMuted}" FontFamily="Segoe UI" FontSize="10" FontWeight="SemiBold" Margin="0,0,0,3"/>
      <StackPanel x:Name="Activity"/>
    </StackPanel>
  </StackPanel>
</Border>
'@
$cardNames = 'Dot','Clock','Chat','NowPanel','NowLabel','NowDetail','JobPanel','JobHead','JobBar','JobBarScale','TurnPct','Seg','TurnText','TeamPanel','TeamHead','Team','BgPanel','BgHead','Bg','StepPanel','StepPct','StepHead','StepTrack','StepFill','StepText','Notice','NoticeText','DetailPanel','Activity'

$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $windowXaml))
$ui = @{}
foreach ($n in 'Shell','GlowLayer','Glow','ModeSaver','ModeNeutral','ModeFull','Zoom','Badge','BadgeText','ThemeNormal','ThemeDADA','ThemeRen','Size75','Size100','Size125','Size150',
               'Dot','Count','Title','Sessions','Legend','MinHit','MinHover','MinBtn','MiniTrack','MiniFill','MenuMini','MenuDetails','MenuProgressOnly','MenuChats','MenuHideIdle','MenuSound','MenuReset','MenuExit','MenuStyle','GearBtn','NoticeBox','Notices','NoticeMore','NoticeShowMore','NoticeShowMoreText','NoticeMoreSep','NoticeClear','NoticeClearText','NoticeX') {
  $ui[$n] = $window.FindName($n)
}

$bc = New-Object System.Windows.Media.BrushConverter
function New-Brush([string]$hex) { $b = $bc.ConvertFromString($hex); $b.Freeze(); $b }
function New-Color([string]$hex) { [System.Windows.Media.ColorConverter]::ConvertFromString($hex) }
function Request-SettingsSync {}   # replaced once the Settings window code is defined (below)
$script:revealing = $false   # true while the slim bar opens or closes (see Set-Mini)
$script:shrinkUntil = 0      # the chats fade out until then, after closing to the bar

# Current theme's brushes, used by code that draws (bars, activity rows, legend).
$script:T = @{}
$script:catBrush = @{}
function Get-CatBrush($cat) { if ($script:catBrush.ContainsKey([string]$cat)) { $script:catBrush[[string]$cat] } else { $script:catBrush['other'] } }
function Get-CatName($cat) { if ($catNames.Contains([string]$cat)) { $catNames[[string]$cat] } else { 'Other' } }

function Build-Legend {
  $ui.Legend.Children.Clear()
  foreach ($k in $catNames.Keys) {
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Orientation = 'Horizontal'; $sp.Margin = '0,0,7,2'
    $r = New-Object System.Windows.Shapes.Rectangle
    $r.Width = 7; $r.Height = 7; $r.RadiusX = 2; $r.RadiusY = 2; $r.Fill = Get-CatBrush $k; $r.Margin = '0,0,3,0'; $r.VerticalAlignment = 'Center'
    if ($k -eq 'think') { $r.Height = 3; $r.RadiusX = 1; $r.RadiusY = 1 }   # matches the thin thinking band in the bar
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $catNames[$k]; $t.Foreground = $script:T.muted; $t.FontSize = 10; $t.FontFamily = 'Segoe UI'
    [void]$sp.Children.Add($r); [void]$sp.Children.Add($t)
    [void]$ui.Legend.Children.Add($sp)
  }
}

# Applies a theme to the whole window (cards follow through the shared resources).
function Set-Theme([string]$name, [bool]$save = $true) {
  if (-not $themes.Contains($name)) { $name = 'Normal' }
  $th = $themes[$name]; $c = $th.ui
  $res = $window.Resources
  $setRes = { param($k, $v) [void]$res.Remove($k); $res.Add($k, $v.PSObject.BaseObject) }
  $grad = New-Object System.Windows.Media.LinearGradientBrush((New-Color $c.bg1), (New-Color $c.bg2), 60.0)
  $grad.Freeze()
  & $setRes 'ShellBg' $grad
  $map = @{ ShellBorder = 'border'; CardBg = 'card'; CardBorder = 'cardBorder'; Track = 'track'; Divider = 'divider'; TextMain = 'text'; TextSub = 'sub'; TextMuted = 'muted'; Accent = 'accent'; Done = 'done'; Fail = 'fail'; NoticeBg = 'noticeBg'; NoticeText = 'noticeText' }
  foreach ($k in $map.Keys) { & $setRes $k (New-Brush $c[$map[$k]]) }
  $badgeBg = New-Object System.Windows.Media.SolidColorBrush((New-Color $c.accent))
  $badgeBg.Opacity = 0.16; $badgeBg.Freeze()
  & $setRes 'BadgeBg' $badgeBg

  $script:T = @{}
  foreach ($k in $c.Keys) { if ($c[$k] -is [string] -and $c[$k].StartsWith('#')) { $script:T[$k] = New-Brush $c[$k] } }
  $script:catBrush = @{}
  foreach ($k in $th.cats.Keys) { $script:catBrush[$k] = New-Brush $th.cats[$k] }

  $ui.Glow.Color = New-Color $c.glow
  $ui.Glow.Opacity = $c.glowOpacity
  if ($th.badge) { $ui.BadgeText.Text = $th.badge; $ui.Badge.Visibility = 'Visible' } else { $ui.Badge.Visibility = 'Collapsed' }
  $ui.ThemeNormal.IsChecked = ($name -eq 'Normal'); $ui.ThemeDADA.IsChecked = ($name -eq 'DADA'); $ui.ThemeRen.IsChecked = ($name -eq 'Ren')
  Build-Legend
  $script:themeName = $name
  if ($save) { $prefs.theme = $name; Save-Prefs }
  Request-SettingsSync
}

function New-Card {
  $el = [Windows.Markup.XamlReader]::Parse($cardXaml)
  $c = @{ root = $el; noticeInfo = $null; wasBusy = $false; busySince = 0; leaving = $false; removeAt = 0; lastPct = 0; lastScale = 0; segW = 0; noticeHideAt = $null
          compact = $false; settleAt = 0 }
  foreach ($n in $cardNames) { $c[$n] = $el.FindName($n) }
  # Cards fade in and rise a few pixels when they appear (see Show-Element), and shrink a little
  # as they leave (scale from the top edge).
  $c.scale = New-Object System.Windows.Media.ScaleTransform(1, 1)
  $tg = New-Object System.Windows.Media.TransformGroup
  [void]$tg.Children.Add($c.scale); [void]$tg.Children.Add((New-Object System.Windows.Media.TranslateTransform))
  $el.RenderTransform = $tg
  $el.RenderTransformOrigin = New-Object System.Windows.Point(0.5, 0)
  $el.Opacity = 0
  $c.Notice.RenderTransform = New-Object System.Windows.Media.TranslateTransform
  return $c
}

# ---------- styles (Settings > Style) ----------
# Each style is a mix of the existing options. $null leaves that option as it is.
$styles = [ordered]@{
  Detailed = @{ label = 'Detailed'; desc = 'Every chat with its steps, timings and recent activity.'; details = $true; progressOnly = $false; mini = $false }
  Simple   = @{ label = 'Simple'; desc = 'Every chat''s timeline and current step. No activity list.'; details = $false; progressOnly = $false; mini = $false }
  Progress = @{ label = 'Show only progress'; desc = 'One coloured line per chat: % done and time left.'; details = $null; progressOnly = $true; mini = $false }
  Mini     = @{ label = 'Minimized bar'; desc = 'One small bar for all chats: % done and time left.'; details = $null; progressOnly = $false; mini = $true }
}
# The preview sits bottom-right on a plain "desktop", where the real window sits, at its real size
# when it fits (the caption says when it is shown smaller).
$pickerXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Claude Progress - Settings" SizeToContent="WidthAndHeight"
        WindowStyle="None" AllowsTransparency="True" Background="Transparent" ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen" Topmost="True" ShowInTaskbar="True" UseLayoutRounding="True">
  <Window.Resources>
    <!-- Keyboard focus ring (WPF shows focus visuals for the keyboard only, not after a click). -->
    <Style x:Key="Ring">
      <Setter Property="Control.Template"><Setter.Value><ControlTemplate>
        <Border CornerRadius="10" Margin="-3" BorderThickness="2" BorderBrush="{DynamicResource Accent}"/>
      </ControlTemplate></Setter.Value></Setter>
    </Style>
    <!-- Buttons: a soft light layer on hover, dimmer when pressed. -->
    <ControlTemplate x:Key="PickBtn" TargetType="Button">
      <Grid>
        <Border x:Name="Bd" CornerRadius="8" Padding="16,8" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}">
          <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
        </Border>
        <Border x:Name="Lift" CornerRadius="8" Background="{TemplateBinding Tag}" Opacity="0" IsHitTestVisible="False"/>
      </Grid>
      <ControlTemplate.Triggers>
        <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Lift" Property="Opacity" Value="0.16"/></Trigger>
        <Trigger Property="IsPressed" Value="True"><Setter TargetName="Bd" Property="Opacity" Value="0.75"/><Setter TargetName="Lift" Property="Opacity" Value="0"/></Trigger>
      </ControlTemplate.Triggers>
    </ControlTemplate>
    <!-- Segmented choice (Size, Performance). -->
    <Style x:Key="Seg" TargetType="RadioButton">
      <Setter Property="FocusVisualStyle" Value="{StaticResource Ring}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Border x:Name="Bd" CornerRadius="6" Height="26" Background="Transparent">
            <ContentPresenter x:Name="Cp" HorizontalAlignment="Center" VerticalAlignment="Center" TextElement.FontSize="12.5" TextElement.FontFamily="Segoe UI" TextElement.Foreground="{DynamicResource TextSub}"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="Background" Value="{DynamicResource CardBg}"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="Bd" Property="Background" Value="{DynamicResource Accent}"/>
              <Setter TargetName="Cp" Property="TextElement.Foreground" Value="#FF1A1816"/>
              <Setter TargetName="Cp" Property="TextElement.FontWeight" Value="SemiBold"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <!-- Style card: a small picture of the window and the style's name. -->
    <Style x:Key="Card" TargetType="RadioButton">
      <Setter Property="FocusVisualStyle" Value="{StaticResource Ring}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Grid>
            <Border x:Name="Bd" CornerRadius="9" BorderThickness="1" Background="Transparent" BorderBrush="{DynamicResource CardBorder}" Padding="10,8">
              <ContentPresenter/>
            </Border>
            <Border x:Name="Hover" CornerRadius="9" Background="{DynamicResource Track}" Opacity="0" IsHitTestVisible="False"/>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Hover" Property="Opacity" Value="0.45"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="Bd" Property="Background" Value="{DynamicResource CardBg}"/>
              <Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource Accent}"/>
              <Setter TargetName="Hover" Property="Opacity" Value="0"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <!-- Theme swatch: drawn in its own theme's colours; the selected one gets a 2px border in its accent. -->
    <Style x:Key="Swatch" TargetType="RadioButton">
      <Setter Property="FocusVisualStyle" Value="{StaticResource Ring}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="RadioButton">
          <Border x:Name="Bd" CornerRadius="8" Background="{TemplateBinding Background}" BorderBrush="{DynamicResource CardBorder}" BorderThickness="1">
            <ContentPresenter/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="Bd" Property="BorderBrush" Value="{DynamicResource TextSub}"/></Trigger>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="Bd" Property="BorderBrush" Value="{Binding BorderBrush, RelativeSource={RelativeSource TemplatedParent}}"/>
              <Setter TargetName="Bd" Property="BorderThickness" Value="2"/>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <!-- On/off switch (a restyled CheckBox): label on the left, switch on the right. -->
    <Style x:Key="Switch" TargetType="CheckBox">
      <Setter Property="FocusVisualStyle" Value="{StaticResource Ring}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="CheckBox">
          <Grid Background="Transparent" MinHeight="44">
            <Grid.ColumnDefinitions><ColumnDefinition/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <ContentPresenter VerticalAlignment="Center"/>
            <Grid Grid.Column="1" Width="34" Height="18" Margin="12,0,4,0" VerticalAlignment="Center">
              <Border x:Name="Track" CornerRadius="9" Background="{DynamicResource Track}" BorderBrush="{DynamicResource TextSub}" BorderThickness="1"/>
              <Ellipse x:Name="Thumb" Width="12" Height="12" Margin="3,0,0,0" HorizontalAlignment="Left" Fill="{DynamicResource TextSub}">
                <Ellipse.RenderTransform><TranslateTransform X="0"/></Ellipse.RenderTransform>
              </Ellipse>
            </Grid>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="IsChecked" Value="True">
              <Setter TargetName="Track" Property="Background" Value="{DynamicResource Accent}"/>
              <Setter TargetName="Track" Property="BorderThickness" Value="0"/>
              <Setter TargetName="Thumb" Property="Fill" Value="#FF1A1816"/>
              <Trigger.EnterActions><BeginStoryboard><Storyboard>
                <DoubleAnimation Storyboard.TargetName="Thumb" Storyboard.TargetProperty="(UIElement.RenderTransform).(TranslateTransform.X)" To="16" Duration="0:0:0.15"><DoubleAnimation.EasingFunction><CubicEase EasingMode="EaseOut"/></DoubleAnimation.EasingFunction></DoubleAnimation>
              </Storyboard></BeginStoryboard></Trigger.EnterActions>
              <Trigger.ExitActions><BeginStoryboard><Storyboard>
                <DoubleAnimation Storyboard.TargetName="Thumb" Storyboard.TargetProperty="(UIElement.RenderTransform).(TranslateTransform.X)" To="0" Duration="0:0:0.15"><DoubleAnimation.EasingFunction><CubicEase EasingMode="EaseOut"/></DoubleAnimation.EasingFunction></DoubleAnimation>
              </Storyboard></BeginStoryboard></Trigger.ExitActions>
            </Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <!-- A slim scrollbar in the theme's colours (the default one is light grey). -->
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="6"/>
      <Setter Property="MinWidth" Value="6"/>
      <Setter Property="Template"><Setter.Value>
        <ControlTemplate TargetType="ScrollBar">
          <Track x:Name="PART_Track" IsDirectionReversed="True" Focusable="False">
            <Track.Thumb>
              <Thumb>
                <Thumb.Template><ControlTemplate TargetType="Thumb"><Border x:Name="T" CornerRadius="3" Background="{DynamicResource TextMuted}" Opacity="0.55"/>
                  <ControlTemplate.Triggers><Trigger Property="IsMouseOver" Value="True"><Setter TargetName="T" Property="Opacity" Value="0.9"/></Trigger></ControlTemplate.Triggers>
                </ControlTemplate></Thumb.Template>
              </Thumb>
            </Track.Thumb>
          </Track>
        </ControlTemplate>
      </Setter.Value></Setter>
    </Style>
    <Style x:Key="Section" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{DynamicResource TextSub}"/>
      <Setter Property="FontFamily" Value="Segoe UI"/>
      <Setter Property="FontSize" Value="10.5"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="0,14,0,6"/>
    </Style>
    <Style x:Key="Help" TargetType="TextBlock">
      <Setter Property="Foreground" Value="{DynamicResource TextSub}"/>
      <Setter Property="FontFamily" Value="Segoe UI"/>
      <Setter Property="FontSize" Value="11.5"/>
      <Setter Property="Margin" Value="0,4,0,0"/>
      <Setter Property="TextWrapping" Value="Wrap"/>
    </Style>
  </Window.Resources>
  <Grid Margin="18">
    <Border CornerRadius="14" Background="{DynamicResource ShellBg}" Margin="1">
      <Border.Effect><DropShadowEffect BlurRadius="24" ShadowDepth="0" Opacity="0.5" Color="Black"/></Border.Effect>
    </Border>
    <Border Width="820" Height="672" CornerRadius="14" Background="{DynamicResource ShellBg}" BorderBrush="{DynamicResource ShellBorder}" BorderThickness="1" Padding="22,18">
      <Grid>
        <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
        <StackPanel x:Name="Head" Background="Transparent">
          <TextBlock Text="Settings" Foreground="{DynamicResource TextMain}" FontFamily="Segoe UI" FontSize="18" FontWeight="SemiBold"/>
          <TextBlock Text="Changes apply right away." Foreground="{DynamicResource TextSub}" FontFamily="Segoe UI" FontSize="12" Margin="0,4,0,0"/>
        </StackPanel>
        <Grid Grid.Row="1" Margin="0,16,0,0">
          <Grid.ColumnDefinitions><ColumnDefinition Width="372"/><ColumnDefinition Width="20"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
          <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,0,8,0" Focusable="False">
            <StackPanel Margin="3,3,3,3">
              <TextBlock Text="STYLE" Style="{StaticResource Section}" Margin="0,0,0,6"/>
              <UniformGrid x:Name="StyleGrid" Columns="2" KeyboardNavigation.TabNavigation="Once" KeyboardNavigation.DirectionalNavigation="None"/>
              <TextBlock Text="THEME" Style="{StaticResource Section}" Margin="0,6,0,6"/>
              <UniformGrid x:Name="ThemeRow" Columns="3" KeyboardNavigation.TabNavigation="Once" KeyboardNavigation.DirectionalNavigation="None"/>
              <TextBlock Text="SIZE" Style="{StaticResource Section}"/>
              <Border CornerRadius="8" Background="{DynamicResource Track}" Padding="3"><UniformGrid x:Name="SizeRow" Rows="1" KeyboardNavigation.TabNavigation="Once" KeyboardNavigation.DirectionalNavigation="None"/></Border>
              <TextBlock Text="Or hold Ctrl and scroll on the window." Style="{StaticResource Help}"/>
              <TextBlock Text="PERFORMANCE" Style="{StaticResource Section}"/>
              <Border CornerRadius="8" Background="{DynamicResource Track}" Padding="3"><UniformGrid x:Name="PerfRow" Rows="1" KeyboardNavigation.TabNavigation="Once" KeyboardNavigation.DirectionalNavigation="None"/></Border>
              <TextBlock x:Name="PerfHelp" Style="{StaticResource Help}"/>
            </StackPanel>
          </ScrollViewer>
          <StackPanel Grid.Column="2">
            <Border Height="250" Margin="0,10,0,0" CornerRadius="10" Background="{DynamicResource Track}" BorderBrush="{DynamicResource CardBorder}" BorderThickness="1" ClipToBounds="True">
              <Grid>
                <Image x:Name="Preview" Stretch="Uniform" StretchDirection="DownOnly" Margin="8" HorizontalAlignment="Center" VerticalAlignment="Center" RenderOptions.BitmapScalingMode="HighQuality"/>
                <TextBlock x:Name="NoPreview" Text="Preview not available" Visibility="Collapsed" Foreground="{DynamicResource TextSub}" FontFamily="Segoe UI" FontSize="12" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Grid>
            </Border>
            <DockPanel Margin="2,8,2,0">
              <TextBlock x:Name="SizeNote" DockPanel.Dock="Right" Foreground="{DynamicResource TextSub}" FontFamily="Segoe UI" FontSize="11"/>
              <TextBlock x:Name="Caption" Foreground="{DynamicResource TextSub}" FontFamily="Segoe UI" FontSize="11" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
            </DockPanel>
            <TextBlock Text="OPTIONS" Style="{StaticResource Section}"/>
            <StackPanel x:Name="Toggles"/>
          </StackPanel>
        </Grid>
        <DockPanel Grid.Row="2" Margin="0,16,0,0" LastChildFill="False">
          <Button x:Name="ExitBtn" DockPanel.Dock="Left" Template="{StaticResource PickBtn}" Background="Transparent" BorderBrush="{DynamicResource Fail}" BorderThickness="1" Tag="{DynamicResource Fail}" Cursor="Hand" FocusVisualStyle="{StaticResource Ring}"
                  ToolTip="Close the progress window (it stays closed until you start a new Claude session or open it from the Start menu)">
            <TextBlock Text="Exit Claude Progress" Foreground="{DynamicResource Fail}" FontFamily="Segoe UI" FontSize="13"/>
          </Button>
          <Button x:Name="UseBtn" DockPanel.Dock="Right" IsDefault="True" IsCancel="True" Template="{StaticResource PickBtn}" Background="{DynamicResource Accent}" Tag="#FFFFFFFF" Cursor="Hand" FocusVisualStyle="{StaticResource Ring}">
            <TextBlock Text="Done" Foreground="#FF1A1816" FontFamily="Segoe UI" FontSize="13" FontWeight="SemiBold" Margin="10,0"/>
          </Button>
          <Button x:Name="MoveBtn" DockPanel.Dock="Right" Margin="0,0,8,0" Template="{StaticResource PickBtn}" Background="{DynamicResource Track}" Tag="#FFFFFFFF" Cursor="Hand" FocusVisualStyle="{StaticResource Ring}"
                  ToolTip="Put the window back in the bottom-right corner">
            <TextBlock Text="Move to corner" Foreground="{DynamicResource TextMain}" FontFamily="Segoe UI" FontSize="13"/>
          </Button>
        </DockPanel>
      </Grid>
    </Border>
  </Grid>
</Window>
'@

if ($SelfTest) {
  $prefs = @{}
  [void][Windows.Markup.XamlReader]::Parse($pickerXaml)
  foreach ($name in $themes.Keys) { Set-Theme $name $false; $card = New-Card; [void]$ui.Sessions.Children.Add($card.root) }
  Write-Output "Window built OK (themes: $($themes.Keys -join ', '))"
  exit 0
}

# ---------- preferences ----------
$prefs = @{ left = $null; top = $null; right = $null; corner = $false; hideIdle = $false; sound = $true; notify = $true; details = $true; scale = 1.0; theme = 'Normal'; mode = 'Neutral'; mini = $false; chats = $true; progressOnly = $false; styleChosen = $false; pickerSeen = $false; prefsVersion = 0 }
if (Test-Path $prefsFile) {
  try {
    $p = Get-Content $prefsFile -Raw | ConvertFrom-Json
    foreach ($k in 'left','top','right','corner','hideIdle','sound','notify','details','scale','theme','mode','mini','chats','progressOnly','styleChosen','pickerSeen','prefsVersion') { if ($null -ne $p.$k) { $prefs[$k] = $p.$k } }
  } catch {}
}
if ($Theme) { $prefs.theme = $Theme }
if ($Mode) { $prefs.mode = $Mode }
if ($Snapshot) { $prefs.scale = 1.0; $prefs.details = $true; $prefs.progressOnly = $false; $prefs.hideIdle = $false; $prefs.left = -10000; $prefs.top = -10000 }
function Save-Prefs {
  if ($Demo -or $Snapshot) { return }   # the demo and previews never change your saved settings
  # The place you chose (homeTop), not where the window had to move to stay on screen.
  if ($window.IsLoaded) {
    $prefs.left = $window.Left
    if ($null -ne $script:homeRight) { $prefs.right = $script:homeRight }
    # In the corner, home is "the bottom of the screen": saved as a flag plus where the window is, not as
    # that bottom edge (on a monitor placed below, that edge is the top of the other monitor).
    $corner = [bool]$script:homeCorner
    $prefs.corner = $corner
    $prefs.top = if ($null -ne $script:homeTop -and -not $corner) { $script:homeTop } else { $window.Top }
  }
  $prefs | ConvertTo-Json | Set-Content -Path $prefsFile -Encoding utf8
}
# Settings version 2 (once): "has seen the style picker" (pickerSeen, any close) is kept apart from
# "chose a style" (styleChosen, only Use or double-click). Older versions set styleChosen on any close.
if (-not $Demo -and -not $Snapshot -and ([int]($prefs.prefsVersion -as [int]) -lt 2)) {
  if ($prefs.styleChosen) { $prefs.pickerSeen = $true; $prefs.styleChosen = $false }
  $prefs.prefsVersion = 2
  try { Save-Prefs } catch {}
}
function Move-ToCorner {
  $wa = if ($window.IsLoaded) { Get-WorkArea } else { [System.Windows.SystemParameters]::WorkArea }
  $h = if ($window.ActualHeight -gt 0) { $window.ActualHeight } else { 300 }
  $w = if ($window.ActualWidth -gt 0) { $window.ActualWidth } else { 468 }
  $window.Left = $wa.Right - $w - 4
  $window.Top = $wa.Bottom - $h - 4
  Set-WindowHome
  # In the corner it stays in the corner: as low as it fits, whatever its height (it grows upward from there).
  $script:homeTop = $wa.Bottom
  $script:homeCorner = $true   # and stays at the bottom when the taskbar or screen changes
}

# Theme menu
$ui.ThemeNormal.Add_Click({ Set-Theme 'Normal' })
$ui.ThemeDADA.Add_Click({ Set-Theme 'DADA' })
$ui.ThemeRen.Add_Click({ Set-Theme 'Ren' })
Set-Theme ([string]$prefs.theme) $false

# Size: scales the whole window, from 60% to 200%.
$sizes = @{ Size75 = 0.75; Size100 = 1.0; Size125 = 1.25; Size150 = 1.5 }
function Set-Scale([double]$v, [bool]$save = $true) {
  $v = [math]::Round([math]::Min(2.0, [math]::Max(0.6, $v)), 2)
  $prefs.scale = $v
  $ui.Zoom.ScaleX = $v; $ui.Zoom.ScaleY = $v
  foreach ($k in $sizes.Keys) { $ui[$k].IsChecked = ([math]::Abs($sizes[$k] - $v) -lt 0.01) }
  if ($save) { Save-Prefs }
  Request-SettingsSync
}
foreach ($k in $sizes.Keys) {
  $ui[$k].Tag = $sizes[$k]
  $ui[$k].Add_Click({ param($sender, $ev) Set-Scale ([double]$sender.Tag) })
}
$ui.Shell.Add_PreviewMouseWheel({
  param($sender, $ev)
  if ([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) {
    $step = if ($ev.Delta -gt 0) { 0.05 } else { -0.05 }
    Set-Scale ($prefs.scale + $step)
    $ev.Handled = $true
  }
})
Set-Scale ([double]$prefs.scale) $false

$ui.MenuDetails.IsChecked = [bool]$prefs.details
$ui.MenuHideIdle.IsChecked = [bool]$prefs.hideIdle
$ui.MenuSound.IsChecked = [bool]$prefs.sound
$ui.MenuDetails.Add_Click({ $prefs.details = $ui.MenuDetails.IsChecked; Save-Prefs; Request-SettingsSync })
# Show only progress: every card becomes a slim row (name, % and time left, the coloured timeline).
# The cards fold or open on the next refresh (see Update-ActiveCard / Update-FinishedCard).
$ui.MenuProgressOnly.IsChecked = [bool]$prefs.progressOnly
$ui.MenuProgressOnly.Add_Click({ $prefs.progressOnly = $ui.MenuProgressOnly.IsChecked; Save-Prefs; Request-SettingsSync })
$ui.MenuHideIdle.Add_Click({ $prefs.hideIdle = $ui.MenuHideIdle.IsChecked; Save-Prefs; Request-SettingsSync })

# Regular Claude chats have no hooks: chat-watch.ps1 reads the Claude app's window and reports them.
$script:chatWatch = $null
function Set-ChatWatch([bool]$on) {
  if ($Demo -or $Snapshot -or $SelfTest) { return }
  if ($script:chatWatch -and -not $script:chatWatch.HasExited) { try { $script:chatWatch.Kill() } catch {} }
  $script:chatWatch = $null
  $watcher = Join-Path $PSScriptRoot 'chat-watch.ps1'
  if ($on -and (Test-Path $watcher)) {
    $every = if ($script:perf.trim -gt 0 -and $script:perf.fps -le 20) { 3000 } else { 1500 }
    $script:chatWatch = Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -PassThru -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$watcher`"", '-ParentPid', $PID, '-IntervalMs', $every)
  }
}
$ui.MenuChats.IsChecked = [bool]$prefs.chats
$ui.MenuChats.Add_Click({ $prefs.chats = $ui.MenuChats.IsChecked; Save-Prefs; Set-ChatWatch $prefs.chats; Request-SettingsSync })
$ui.MenuSound.Add_Click({ $prefs.sound = $ui.MenuSound.IsChecked; Save-Prefs; Request-SettingsSync })
$ui.MenuReset.Add_Click({ Move-ToCorner; Save-Prefs })
$ui.MenuExit.Add_Click({ $window.Close() })
# Notes (see Update-Notices): the bar's × dismisses the newest; the "+N more" row clears them all.
$ui.NoticeX.Add_Click({ try { if ($script:notices.Count) { Remove-Notice $script:notices[0].key; Update-View } } catch { Write-UiError $_ } })   # (the bar shows the next note at once)
$ui.NoticeShowMore.Add_MouseLeftButtonUp({ try { $script:noteShowAll = -not $script:noteShowAll; Update-NoticeLook ([double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) } catch { Write-UiError $_ } })
$ui.NoticeClear.Add_MouseLeftButtonUp({ try { if ($script:noteUndo) { Undo-ClearNotices } else { Clear-Notices } } catch { Write-UiError $_ } })
# The two links underline on hover, so they read as things to click.
foreach ($l in @(@($ui.NoticeShowMore, $ui.NoticeShowMoreText), @($ui.NoticeClear, $ui.NoticeClearText))) {
  $l[0].Tag = $l[1]
  $l[0].Add_MouseEnter({ param($sender, $ev) $sender.Tag.TextDecorations = [System.Windows.TextDecorations]::Underline })
  $l[0].Add_MouseLeave({ param($sender, $ev) $sender.Tag.TextDecorations = $null })
}
# Minimize: shrink to a slim bar (status, time left, a thin progress line). The window has no
# taskbar button, so a real minimize would make it vanish.
# Origin-aware: the window is anchored at its right edge, so it shrinks toward the button you clicked,
# and the full view folds down into the slim bar (width and height morph together). Restore unfolds
# from the same corner.
function Write-UiError($err) {
  try { Add-Content -Path (Join-Path $root 'window-errors.log') -Value "$(Get-Date -Format s) $($err.Exception.Message) @ line $($err.InvocationInfo.ScriptLineNumber)" } catch {}
}
function Set-Mini([bool]$on, [bool]$save = $true) {
  # The refresh below takes a moment: the morph starts after it, on a fresh frame (see Start-Anim).
  if (-not $save) { Set-MiniNow $on $save; return }   # (at startup, before the motion helpers exist)
  $prevIn = $script:inView; $script:inView = $true
  try { Set-MiniNow $on $save } finally { $script:inView = $prevIn; if (-not $prevIn) { Invoke-AnimQueue } }
}
function Set-MiniNow([bool]$on, [bool]$save) {
  $morph = $save -and $script:perf.anim -and -not $Snapshot -and $window.IsLoaded
  $oldW = $ui.Shell.ActualWidth; $oldH = $ui.Shell.ActualHeight
  $prefs.mini = $on
  $ui.MenuMini.IsChecked = $on
  $ui.MinBtn.Text = if ($on) { [string][char]0xE923 } else { [string][char]0xE921 }
  $ui.MinHit.ToolTip = if ($on) { 'Restore' } else { 'Minimize' }
  $newW = if ($on) { 330 } else { 440 }
  # (Set-Mini also runs at startup, before the motion section defines $P_Width / $P_Height.)
  $ui.Shell.BeginAnimation([System.Windows.FrameworkElement]::WidthProperty, $null)
  $ui.Shell.BeginAnimation([System.Windows.FrameworkElement]::HeightProperty, $null)
  $ui.Shell.Width = $newW
  # The cards are hidden in the slim bar, so when it opens (or closes) they take their new shape at
  # once: the window then grows to their real final size instead of to their old size and snapping.
  if ($save) { Save-Prefs; $script:revealing = $true; try { Update-View } catch {} finally { $script:revealing = $false } }
  Request-SettingsSync
  if ($morph) {
    Invoke-Unheld { $ui.Shell.Measure((New-Object System.Windows.Size($newW, [double]::PositiveInfinity))) }
    $newH = $ui.Shell.DesiredSize.Height
    $ui.Shell.ClipToBounds = $true
    Set-PropAnim $ui.Shell $P_Width $oldW $newW 300 $true
    Set-PropAnim $ui.Shell $P_Height $oldH $newH 300 $true
    if (-not $on) { $script:shrinkUntil = 0; $ui.Sessions.BeginAnimation($P_Opacity, $null); $ui.Sessions.Opacity = 0; Move-To $ui.Sessions $P_Opacity 1 300 }
    else {
      # Closing to the bar: the chats stay (clipped) and fade out while the window shrinks around them,
      # so there is never an empty frame; Update-View hides them once the shrink is done.
      $script:shrinkUntil = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + 280
      Add-AfterAnim { $script:shrinkUntil = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + 280 }
      # Hidden exactly as the shrink ends (not at the next refresh), so the window never grows back to fit them.
      $hideT = New-Object System.Windows.Threading.DispatcherTimer
      $hideT.Interval = [TimeSpan]::FromMilliseconds(280)
      $hideT.Add_Tick({ param($sender, $ev) $sender.Stop(); if ($prefs.mini) { $ui.Sessions.Visibility = 'Collapsed' } })
      Add-AfterAnim ({ $hideT.Start() }.GetNewClosure())   # (counts from when the shrink really starts)
      $ui.Sessions.Visibility = 'Visible'; $ui.Sessions.BeginAnimation($P_Opacity, $null); $ui.Sessions.Opacity = 1; Move-To $ui.Sessions $P_Opacity 0 250
      $ui.Legend.Visibility = 'Collapsed'
    }
  }
}
# Affordance: a soft highlight under the button while the pointer is over it (150ms ease).
$ui.MinHit.Add_MouseEnter({ Move-To $ui.MinHover $P_Opacity 1 150; $ui.MinBtn.Foreground = $script:T.text })
$ui.MinHit.Add_MouseLeave({ Move-To $ui.MinHover $P_Opacity 0 150; $ui.MinBtn.Foreground = $script:T.muted })
# Gear: opens Settings. The button handles the click itself, so it never starts a drag or the
# double-click minimize.
$ui.GearBtn.Add_Click({ try { Show-Settings } catch { Write-UiError $_ } })
# Right-click does nothing: the gear is the one way into Settings (plus the Start menu). The old quick
# menu stays defined (its items keep the settings in step) but never opens.
$ui.Shell.Add_ContextMenuOpening({ param($sender, $ev) $ev.Handled = $true })
$ui.MinHit.Add_MouseLeftButtonDown({ param($sender, $ev) $ev.Handled = $true; try { Set-Mini (-not $prefs.mini) } catch { Write-UiError $_ } })
$ui.MenuMini.Add_Click({ try { Set-Mini ([bool]$ui.MenuMini.IsChecked) } catch { Write-UiError $_ } })
$ui.Shell.Add_MouseLeftButtonDown({
  param($sender, $ev)
  if ($ev.ClickCount -eq 2) { try { Set-Mini (-not $prefs.mini) } catch { Write-UiError $_ }; return }
  # (While dragging, a size change must not pull the window back to where it was.)
  # Mid-transition the window is held at one size with the content sliding inside it: end that first,
  # so what you drag (and the place saved) is the window as it looks.
  if ($script:frozen) { try { $script:animUntil = 0; Exit-Freeze } catch {} }
  $x0 = $window.Left; $y0 = $window.Top
  $script:dragging = $true
  try { $window.DragMove() } catch {} finally { $script:dragging = $false }
  # Only a real move sets the window's place: a plain click (on a note, say) must not make wherever
  # the window had to move to (to stay on screen) its new home.
  $moved = [math]::Abs($window.Left - $x0) -gt 2 -or [math]::Abs($window.Top - $y0) -gt 2
  try { if ($moved) { Set-WindowHome; Save-Prefs }; Set-WindowTop } catch {}
})
if (-not $Snapshot) { Set-Mini ([bool]$prefs.mini) $false }

# Styles: which one is on now, and switching to one (it sets the same options the menu does).
function Get-StyleName {
  if ($prefs.mini) { 'Mini' } elseif ($prefs.progressOnly) { 'Progress' } elseif ($prefs.details) { 'Detailed' } else { 'Simple' }
}
function Set-Style([string]$name) {
  if (-not $styles.Contains($name)) { return }
  $st = $styles[$name]
  if ($null -ne $st.details) { $prefs.details = $st.details; $ui.MenuDetails.IsChecked = $st.details }
  $prefs.progressOnly = $st.progressOnly; $ui.MenuProgressOnly.IsChecked = $st.progressOnly
  $prefs.styleChosen = $true
  if ([bool]$prefs.mini -ne $st.mini) { Set-Mini $st.mini } else { Save-Prefs; try { Update-View } catch {} }
}
# The picker: the styles on the left, a picture of the real window in that style on the right
# (in the current theme; made by -Snapshot <folder> -StylePreviews, see tools\make-style-previews.ps1).
$script:pick = $null
function Get-StylePreview([string]$name) {
  $dir = Join-Path $PSScriptRoot 'previews'
  foreach ($th in @($script:themeName, 'Normal')) {
    $f = Join-Path $dir "style-$name-$th.png"
    if (-not (Test-Path -LiteralPath $f)) { continue }
    if (-not $script:pick.cache.ContainsKey($f)) {
      $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
      $bmp.BeginInit(); $bmp.CacheOption = 'OnLoad'; $bmp.UriSource = New-Object System.Uri($f); $bmp.EndInit(); $bmp.Freeze()
      $script:pick.cache[$f] = $bmp
    }
    return $script:pick.cache[$f]
  }
  return $null
}
# ---------- Settings window ----------
# Every option in one place, drawn as pictures and switches, with a live preview of the window on the
# right. Changes apply (and are saved) right away; Done or Esc just closes it.
$perfHelp = @{ Saver = 'Least CPU and memory, no animation.'; Neutral = 'Smooth and light.'; Full = 'Smoothest, 60 fps.' }
$themeLabels = @{ Normal = 'Normal'; DADA = 'DADA'; Ren = 'REN' }
function Get-SizeLabel {
  foreach ($k in $sizes.Keys) { if ([math]::Abs($sizes[$k] - [double]$prefs.scale) -lt 0.01) { return @{ Size75 = 'Small'; Size100 = 'Medium'; Size125 = 'Large'; Size150 = 'Extra large' }[$k] } }
  return ('{0:0}%' -f ([double]$prefs.scale * 100))
}
$thumbCrop = @{ Detailed = 306; Simple = 196 }   # top of the crop (the "Activity" / "This step" label), in window units
function Get-StyleThumb([string]$name) {
  $img = Get-StylePreview $name
  if (-not $img -or -not $thumbCrop.ContainsKey($name)) { return $img }
  $key = "thumb|$name|$($img.GetHashCode())"
  if (-not $script:pick.cache.ContainsKey($key)) {
    $k = $img.PixelWidth / $img.Width
    $y = [int]([math]::Min($img.PixelHeight - 2, $thumbCrop[$name] * $k))
    $h = [int]([math]::Min($img.PixelHeight - $y, 150 * $k))
    $x = [int](24 * $k)   # inside the card, so its dark edges do not show as bands
    $w = [int]($img.PixelWidth - 2 * $x)
    $c = New-Object System.Windows.Media.Imaging.CroppedBitmap($img, (New-Object System.Windows.Int32Rect($x, $y, $w, $h)))
    $c.Freeze()
    $script:pick.cache[$key] = $c
  }
  return $script:pick.cache[$key]
}
function Update-SizeNote {
  $pk = $script:pick
  if (-not $pk) { return }
  if (-not $pk.img) { $pk.SizeNote.Text = ''; return }
  $w = $pk.Preview.ActualWidth
  if ($w -le 0) { return }
  # Previews are made at Medium size.
  $sc = [double]$prefs.scale
  $pk.SizeNote.Text = if ($w + 0.5 -lt $pk.img.Width) { 'Shown smaller to fit' }
    elseif ([math]::Abs($sc - 1) -lt 0.01) { 'Actual size' }
    elseif ($sc -gt 1) { 'Your window is larger' } else { 'Your window is smaller' }
}
function Update-SettingsPreview {
  $pk = $script:pick
  if (-not $pk) { return }
  $name = Get-StyleName
  $img = Get-StylePreview $name
  $changed = -not [object]::ReferenceEquals($pk.img, $img)
  $pk.img = $img
  $pk.Preview.Source = $img
  $pk.NoPreview.Visibility = if ($img) { 'Collapsed' } else { 'Visible' }
  $pk.Caption.Text = '{0}  ·  {1}  ·  {2}' -f $styles[$name].label, $themeLabels[[string]$script:themeName], (Get-SizeLabel)
  [System.Windows.Automation.AutomationProperties]::SetName($pk.Preview, ('Preview: ' + $pk.Caption.Text))
  Update-SizeNote
  if ($changed -and $img -and $script:perf.anim -and -not $script:reduce) { $pk.Preview.BeginAnimation($P_Opacity, $null); $pk.Preview.Opacity = 0; Move-To $pk.Preview $P_Opacity 1 180 }
}
# Puts every control back in step with the settings (after a change here, from the old menu items
# menu, a double-click, Ctrl + scroll, or a theme change, which also swaps this window's colours).
function Sync-Settings {
  $pk = $script:pick
  if (-not $pk) { return }
  $pk.busy = $true
  try {
    foreach ($k in @($window.Resources.Keys)) { $pk.win.Resources[$k] = $window.Resources[$k] }
    $cur = Get-StyleName
    foreach ($k in $pk.cards.Keys) { $pk.cards[$k].IsChecked = ($k -eq $cur); $pk.thumbs[$k].Source = Get-StyleThumb $k }
    foreach ($k in $pk.swatches.Keys) { $pk.swatches[$k].IsChecked = ($k -eq $script:themeName) }
    foreach ($k in $pk.sizes.Keys) { $pk.sizes[$k].IsChecked = ([math]::Abs($sizes[$k] - [double]$prefs.scale) -lt 0.01) }
    foreach ($k in $pk.perfs.Keys) { $pk.perfs[$k].IsChecked = ($k -eq [string]$prefs.mode) }
    $pk.PerfHelp.Text = $perfHelp[[string]$prefs.mode]
    foreach ($k in $pk.perfs.Keys) { [System.Windows.Automation.AutomationProperties]::SetHelpText($pk.perfs[$k], $perfHelp[$k]) }
    foreach ($k in $pk.switches.Keys) { $pk.switches[$k].IsChecked = [bool]$prefs[$k] }
  } finally { $pk.busy = $false }
  Update-SettingsPreview
}
function Request-SettingsSync { if ($script:pick -and -not $script:pick.busy) { try { Sync-Settings } catch { Write-UiError $_ } } }
# -focus: you opened it yourself (Start menu, gear, menu, installer), so it may take the keyboard.
#   Opened by itself (often while you type to Claude) it never does, so a stray key can't change anything.
function Show-Settings([bool]$first = $false, [bool]$focus = $true) {
  if ($script:pick) {
    # Already open (maybe quietly): when you asked for it, bring it forward with the keyboard on it.
    if ($focus) { try { $script:pick.win.Activate() | Out-Null; Set-SettingsFocus } catch {} }
    return
  }
  $win = [Windows.Markup.XamlReader]::Parse($pickerXaml)
  $pk = @{ win = $win; cache = @{}; busy = $true; img = $null
           cards = [ordered]@{}; thumbs = @{}; swatches = [ordered]@{}; sizes = [ordered]@{}; perfs = [ordered]@{}; switches = [ordered]@{} }
  foreach ($n in 'Head','StyleGrid','ThemeRow','SizeRow','PerfRow','PerfHelp','Toggles','Preview','SizeNote','NoPreview','Caption','MoveBtn','ExitBtn','UseBtn') { $pk[$n] = $win.FindName($n) }
  $script:pick = $pk
  try {
  foreach ($k in @($window.Resources.Keys)) { $win.Resources[$k] = $window.Resources[$k] }   # the current theme
  $white = New-Brush '#FFFFFFFF'; $pk.MoveBtn.Tag = $white; $pk.UseBtn.Tag = $white
  $res = $win.Resources
  $addText = {
    param($text, [double]$size, [string]$brushKey, [string]$weight = 'Normal')
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontFamily = 'Segoe UI'; $t.FontSize = $size; $t.FontWeight = $weight; $t.TextWrapping = 'Wrap'
    $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $brushKey)
    $t
  }

  # Style: four cards, each a small picture of the window.
  foreach ($name in $styles.Keys) {
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.GroupName = 'Style'; $rb.Style = $res['Card']; $rb.Margin = '0,0,8,8'; $rb.Tag = $name
    $rb.ToolTip = $styles[$name].desc
    [System.Windows.Automation.AutomationProperties]::SetName($rb, ('Style: {0}. {1}' -f $styles[$name].label, $styles[$name].desc))
    $sp = New-Object System.Windows.Controls.StackPanel
    $im = New-Object System.Windows.Controls.Image
    $crop = $thumbCrop.ContainsKey($name)
    $im.Stretch = $(if ($crop) { 'UniformToFill' } else { 'Uniform' }); $im.VerticalAlignment = 'Center'; $im.HorizontalAlignment = 'Center'; $im.Margin = $(if ($crop) { '0' } else { '2' })
    [System.Windows.Media.RenderOptions]::SetBitmapScalingMode($im, 'HighQuality')
    $frame = New-Object System.Windows.Controls.Border
    $frame.Height = 48; $frame.ClipToBounds = $true; $frame.CornerRadius = 6; $frame.Child = $im
    $frame.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Track')
    $lbl = & $addText $styles[$name].label 12.5 'TextMain' 'SemiBold'; $lbl.Margin = '0,6,0,0'
    [void]$sp.Children.Add($frame); [void]$sp.Children.Add($lbl)
    $rb.Content = $sp
    $rb.Add_Checked({ param($sender, $ev) if ($script:pick.busy) { return }; try { Set-Style ([string]$sender.Tag); Request-SettingsSync } catch { Write-UiError $_ } })
    [void]$pk.StyleGrid.Children.Add($rb)
    $pk.cards[$name] = $rb; $pk.thumbs[$name] = $im
  }
  # Theme: three swatches, each drawn in its own colours.
  $tiles = [ordered]@{ Normal = @('#FF242220', '#FFD97757'); DADA = @('#FF2A1747', '#FFC38BFF'); Ren = @('#FF102540', '#FF4FB8FF') }
  foreach ($name in $tiles.Keys) {
    $rb = New-Object System.Windows.Controls.RadioButton
    $rb.GroupName = 'Theme'; $rb.Style = $res['Swatch']; $rb.Height = 44; $rb.Margin = $(if ($name -eq 'Ren') { '0' } else { '0,0,8,0' }); $rb.Tag = $name
    $rb.Background = New-Brush $tiles[$name][0]; $rb.BorderBrush = New-Brush $tiles[$name][1]
    [System.Windows.Automation.AutomationProperties]::SetName($rb, "Theme: $($themeLabels[$name])")
    $g = New-Object System.Windows.Controls.StackPanel
    $g.Orientation = 'Horizontal'; $g.VerticalAlignment = 'Center'; $g.Margin = '12,0,0,0'
    $dot = New-Object System.Windows.Shapes.Ellipse
    $dot.Width = 14; $dot.Height = 14; $dot.Fill = New-Brush $tiles[$name][1]; $dot.VerticalAlignment = 'Center'
    $tn = New-Object System.Windows.Controls.TextBlock
    $tn.Text = $themeLabels[$name]; $tn.Foreground = New-Brush '#FFFFFFFF'; $tn.FontFamily = 'Segoe UI'; $tn.FontSize = 12; $tn.FontWeight = 'SemiBold'
    $tn.Margin = '8,0,0,0'; $tn.VerticalAlignment = 'Center'
    [void]$g.Children.Add($dot); [void]$g.Children.Add($tn)
    $rb.Content = $g
    $rb.Add_Checked({ param($sender, $ev) if ($script:pick.busy) { return }; try { Set-Theme ([string]$sender.Tag); Sync-Settings } catch { Write-UiError $_ } })
    [void]$pk.ThemeRow.Children.Add($rb)
    $pk.swatches[$name] = $rb
  }
  # Size and Performance: segmented choices.
  $segs = @(
    @{ row = $pk.SizeRow; map = $pk.sizes; group = 'Size'; items = [ordered]@{ Size75 = 'Small'; Size100 = 'Medium'; Size125 = 'Large'; Size150 = 'Extra large' } },
    @{ row = $pk.PerfRow; map = $pk.perfs; group = 'Perf'; items = [ordered]@{ Saver = 'Saver'; Neutral = 'Neutral'; Full = 'Full power' } })
  foreach ($sg in $segs) {
    foreach ($k in $sg.items.Keys) {
      $rb = New-Object System.Windows.Controls.RadioButton
      $rb.GroupName = $sg.group; $rb.Style = $res['Seg']; $rb.Content = $sg.items[$k]; $rb.Tag = $k
      [System.Windows.Automation.AutomationProperties]::SetName($rb, ('{0}: {1}' -f $(if ($sg.group -eq 'Size') { 'Size' } else { 'Performance' }), $sg.items[$k]))
      if ($sg.group -eq 'Size') {
        $rb.Add_Checked({ param($sender, $ev) if ($script:pick.busy) { return }; try { Set-Scale $sizes[[string]$sender.Tag]; Request-SettingsSync } catch { Write-UiError $_ } })
      } else {
        $rb.Add_Checked({ param($sender, $ev) if ($script:pick.busy) { return }; try { Set-Mode ([string]$sender.Tag); Request-SettingsSync } catch { Write-UiError $_ } })
      }
      [void]$sg.row.Children.Add($rb)
      $sg.map[$k] = $rb
    }
  }
  # Options: on/off switches, kept in step with the (hidden) menu items.
  $opts = [ordered]@{
    chats    = @('Show regular Claude chats', 'Also show Claude desktop app chats.', 'MenuChats')
    hideIdle = @('Hide when Claude is idle', 'The window comes back when Claude starts working.', 'MenuHideIdle')
    notify   = @('Keep a note when a job ends', 'Failures and errors stay until you close them. Finished jobs clear after an hour.', $null)
    sound    = @('Play sounds', 'A chime when a long job ends or a new note appears.', 'MenuSound') }
  foreach ($k in $opts.Keys) {
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Style = $res['Switch']; $cb.Tag = $k
    [System.Windows.Automation.AutomationProperties]::SetName($cb, $opts[$k][0])
    [System.Windows.Automation.AutomationProperties]::SetHelpText($cb, $opts[$k][1])
    $sp = New-Object System.Windows.Controls.StackPanel
    [void]$sp.Children.Add((& $addText $opts[$k][0] 13 'TextMain'))
    $h = & $addText $opts[$k][1] 11.5 'TextSub'; $h.Margin = '0,2,0,0'; [void]$sp.Children.Add($h)
    $cb.Content = $sp
    $cb.Add_Click({ param($sender, $ev)
      try {
        $key = [string]$sender.Tag; $on = [bool]$sender.IsChecked
        $prefs[$key] = $on
        $menu = @{ chats = 'MenuChats'; hideIdle = 'MenuHideIdle'; sound = 'MenuSound' }[$key]
        if ($menu) { $ui[$menu].IsChecked = $on }
        Save-Prefs
        if ($key -eq 'chats') { Set-ChatWatch $on }
      } catch { Write-UiError $_ } })
    [void]$pk.Toggles.Children.Add($cb)
    $pk.switches[$k] = $cb
  }
  foreach ($grp in $pk.StyleGrid, $pk.ThemeRow, $pk.SizeRow, $pk.PerfRow) {
    $grp.Add_PreviewKeyDown({ param($sender, $ev)
      $k = [string]$ev.Key
      if ('Left','Right','Up','Down' -notcontains $k) { return }
      $items = @($sender.Children)
      $i = [array]::IndexOf($items, [System.Windows.Input.Keyboard]::FocusedElement)
      if ($i -lt 0) { return }
      $cols = if ($sender.Columns -gt 0) { $sender.Columns } else { $items.Count }
      $step = switch ($k) { 'Left' { -1 } 'Right' { 1 } 'Up' { -$cols } 'Down' { $cols } }
      if ($cols -eq $items.Count -and ($k -eq 'Up' -or $k -eq 'Down')) { $step = [math]::Sign($step) }
      $j = ($i + $step + $items.Count) % $items.Count
      $items[$j].IsChecked = $true; [void]$items[$j].Focus()
      $ev.Handled = $true })
    $grp.Add_GotKeyboardFocus({ param($sender, $ev)
      # Tabbing in lands on the chosen item, not the first one.
      $old = $ev.OldFocus -as [System.Windows.DependencyObject]
      if ($old -and $sender.IsAncestorOf($old)) { return }
      $sel = @($sender.Children | Where-Object { $_.IsChecked }) | Select-Object -First 1
      if ($sel -and -not [object]::ReferenceEquals($sel, $ev.NewFocus)) { [void]$sel.Focus() } })
  }
  $pk.MoveBtn.Add_Click({ try { Move-ToCorner; Save-Prefs } catch { Write-UiError $_ } })
  $pk.ExitBtn.Add_Click({ $window.Close() })
  $pk.UseBtn.Add_Click({ $script:pick.win.Close() })
  $pk.Head.Add_MouseLeftButtonDown({ try { $script:pick.win.DragMove() } catch {} })
  $pk.Preview.Add_SizeChanged({ try { Update-SizeNote } catch {} })
  # However it closes, it counts as seen, so it only opens by itself once. Closing restarts the
  # idle grace, so a hidden-while-idle window stays a moment to show the new look.
  $win.Add_Closed({
    $script:pick = $null   # first, so it can always be opened again
    $script:startedAt = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    if (-not $prefs.pickerSeen) { $prefs.pickerSeen = $true; try { Save-Prefs } catch { Write-UiError $_ } }
  })
  Sync-Settings
  if (-not $focus) {
    $win.ShowActivated = $false
    $win.Show()
  } else {
    $win.Add_ContentRendered({ try { Set-SettingsFocus } catch {} })
    $win.Show(); [void]$win.Activate()
  }
  } catch {
    # Building it failed (for example a damaged preview picture): forget it, so it can be opened again
    # and the window can still hide while idle.
    $script:pick = $null
    try { $win.Close() } catch {}
    throw
  }
}
# Keyboard focus on the selected style card (Tab moves on through the rest).
function Set-SettingsFocus {
  $pk = $script:pick
  if (-not $pk) { return }
  $c = $pk.cards[(Get-StyleName)]
  if ($c) { [void]$c.Focus() }
}
$ui.MenuStyle.Add_Click({ try { Show-Settings } catch { Write-UiError $_ } })
# A background install (inside the Claude app) leaves an "open-picker" note holding the time it was
# written. A fresh note opens the picker quietly; the note is always deleted, and one older than
# 2 minutes is ignored, so a leftover can never open it later. Checked at start and on every refresh
# (a copy may already be running when the note appears). Returns $true if it opened the picker.
function Use-PickerNote([bool]$open) {
  if ($Demo -or $Snapshot) { return $false }
  $note = Join-Path $root 'open-picker'
  if (-not (Test-Path -LiteralPath $note)) { return $false }
  $at = 0
  try { $at = ([IO.File]::ReadAllText($note)).Trim() -as [double] } catch {}
  Remove-Item -LiteralPath $note -Force -ErrorAction SilentlyContinue
  $fresh = $at -and ([double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() - $at) -lt 120000
  if ($open -and $fresh) { Show-Settings $true $false; return $true }
  return $false
}
# The window's top edge stays where you put it (homeTop) as it grows and shrinks, in every style and
# size: it grows and shrinks downward. Only when it would run off the bottom of the screen does it
# move up, just as far as it must, and it comes back down as soon as it gets shorter again.
$script:homeTop = $null
$script:homeCorner = $false   # home is "the bottom of the screen" (Move to corner), not a fixed spot
$script:homeRight = $null   # the right edge you chose (a bigger size grows to the left)
$script:dragging = $false
# The work area (screen minus taskbar) of the monitor the window is on, in WPF units.
try { Add-Type -AssemblyName System.Windows.Forms } catch {}   # (Screen: which monitor the window is on)
function Get-WorkArea {
  try {
    $h = (New-Object System.Windows.Interop.WindowInteropHelper $window).Handle
    $src = [System.Windows.PresentationSource]::FromVisual($window)
    if ($h -ne [IntPtr]::Zero -and $src) {
      $r = [System.Windows.Forms.Screen]::FromHandle($h).WorkingArea
      $m = $src.CompositionTarget.TransformFromDevice
      $p1 = $m.Transform((New-Object System.Windows.Point($r.Left, $r.Top))); $p2 = $m.Transform((New-Object System.Windows.Point($r.Right, $r.Bottom)))
      return New-Object System.Windows.Rect($p1, $p2)
    }
  } catch {}
  return [System.Windows.SystemParameters]::WorkArea
}
function Set-WindowTop {
  # (Never taller than the screen, for the same reason: see Expand-Freeze.)
  try { $wa0 = Get-WorkArea; if (-not $Snapshot -and $wa0.Height -gt 100 -and [math]::Abs($window.MaxHeight - $wa0.Height) -gt 0.5) { $window.MaxHeight = $wa0.Height } } catch {}
  if ($null -eq $script:homeTop -or $Snapshot -or $script:dragging -or $script:frozen) { return }
  $wa = Get-WorkArea
  if ($script:homeCorner) { $script:homeTop = $wa.Bottom }   # the corner follows the screen's bottom as it is now
  $top = [math]::Max($wa.Top, [math]::Min([double]$script:homeTop, $wa.Bottom - $window.ActualHeight - 4))
  if ([math]::Abs($window.Top - $top) -gt 0.5) { $window.Top = $top }
  # Sideways the same way: the right edge stays, unless the window would run off the screen.
  if ($null -ne $script:homeRight -and $window.ActualWidth -gt 0) {
    $left = [math]::Max($wa.Left, [math]::Min([double]$script:homeRight - $window.ActualWidth, $wa.Right - $window.ActualWidth))
    if ([math]::Abs($window.Left - $left) -gt 0.5) { $window.Left = $left }
  }
}
# Remembers where you put the window (after a drag, Move to corner or at start).
function Set-WindowHome { $script:homeTop = $window.Top; $script:homeCorner = $false; if ($window.ActualWidth -gt 0) { $script:homeRight = $window.Left + $window.ActualWidth } }
$window.Add_SizeChanged({ try { Set-WindowTop } catch {} })
# Limited from the very first layout, before it is ever drawn taller than the screen.
if (-not $Snapshot) { try { $window.MaxHeight = [System.Windows.SystemParameters]::WorkArea.Height } catch {} }

# ---------- helpers ----------
function Format-Ms([double]$ms) {
  $t = [math]::Max(0, [math]::Round($ms / 1000))
  $m = [math]::Floor($t / 60)
  if ($m -gt 0) { return ('{0}m {1:00}s' -f $m, ($t % 60)) }
  return ('{0}s' -f $t)
}
function Get-List($x) { if ($null -eq $x) { return @() } return @($x) }
function Get-Finite($v) { $d = $v -as [double]; if ($null -ne $d -and -not [double]::IsNaN($d) -and -not [double]::IsInfinity($d)) { return $d } return $null }
# When a working chat is waiting for your OK: the time it started waiting, or $null.
function Get-WaitSince($s, [double]$now) {
  if (-not $s -or -not $s.needsYou -or $s.needsYou -is [string] -or $s.needsYou -is [ValueType]) { return $null }
  $since = Get-Finite $s.needsYou.since; $t0 = Get-Finite $s.turnStartedAt
  if ($null -eq $since -or $null -eq $t0 -or $since -lt $t0 -or $since -gt $now + 5000) { return $null }
  return $since
}

# A readable name for a chat: its folder, plus the start of the message that started this job.
function Get-ChatName($s) {
  $folder = if ($s.cwd) { ([string]$s.cwd -replace '[\\/]+$', '') -replace '^.*[\\/]', '' } else { '' }
  if (-not $folder -or $folder -like 'scratch-*') { $folder = 'No folder' }
  if ($s.title) { return "$folder  ·  $($s.title)" }
  return $folder
}

# ---------- motion ----------
# Data arrives every 500ms. Continuous values (bars, the growing timeline segment) are handed a
# target slightly AHEAD in time and glide to it linearly, so they move steadily instead of stepping.
# State changes (a re-estimate pulling a bar back, cards and notices entering or leaving) use a
# strong ease-out. With Windows animations turned off, movement is dropped and fades are kept.
$LEAD = 600   # ms ahead; a little over one refresh, so motion never stalls between refreshes
$script:reduce = -not [System.Windows.SystemParameters]::ClientAreaAnimation
$easeOut = New-Object System.Windows.Media.Animation.KeySpline(0.23, 1, 0.32, 1)
$P_Opacity = [System.Windows.UIElement]::OpacityProperty
$P_Width = [System.Windows.FrameworkElement]::WidthProperty
$P_ScaleX = [System.Windows.Media.ScaleTransform]::ScaleXProperty
$P_X = [System.Windows.Media.TranslateTransform]::XProperty
$P_Y = [System.Windows.Media.TranslateTransform]::YProperty

# Animates one property from wherever it is now. 'linear' for steady progress, 'out' for state changes.
# While a fold, morph or note is moving, the refresh holds back its heavy work (it runs on the same
# thread as the animations, so a long refresh makes them stutter). See the timer tick.
$script:animUntil = 0.0
function Set-AnimBusy([int]$ms, [double]$grow = 0) {
  $u = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + $ms
  if ($u -gt $script:animUntil) { $script:animUntil = $u }
  if ($grow -gt 0) { $script:freezeGrow += $grow * $ui.Zoom.ScaleY }
  if (-not $script:freezePending) { $script:freezePending = $true; [void]$window.Dispatcher.BeginInvoke([Action]{ try { Enter-Freeze } catch { Write-UiError $_ } }, [System.Windows.Threading.DispatcherPriority]::Normal) }
}
# Resize once per transition: while a layout animation runs, the window keeps one size and place
# (the union of where it is and where it can end up) and the content slides inside it by a render
# offset that follows the same rule as Set-WindowTop. The empty part is transparent (click-through).
$script:frozen = $false; $script:freezePending = $false; $script:freezeGrow = 0.0
$script:freezeShift = New-Object System.Windows.Media.TranslateTransform
$script:freezeHooked = $false
$script:freezeTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:freezeTimer.Add_Tick({ try { Exit-Freeze } catch { Write-UiError $_ } })
function Get-HomeTopFor([double]$h) { $wa = Get-WorkArea; if ($script:homeCorner) { $script:homeTop = $wa.Bottom }; [math]::Max($wa.Top, [math]::Min([double]$script:homeTop, $wa.Bottom - $h - 4)) }
function Enter-Freeze {
  $script:freezePending = $false; $grow = $script:freezeGrow; $script:freezeGrow = 0.0
  if ($null -eq $script:homeTop -or $Snapshot -or $script:dragging -or -not $window.IsLoaded) { return }
  $root = $window.Content
  if (-not $script:frozen) {
    if (-not $script:freezeHooked) { $script:freezeHooked = $true; $root.RenderTransform = $script:freezeShift; $root.Add_SizeChanged({ try { Update-FreezeShift } catch {} }) }
    $script:freezeShift.Y = 0
    $script:frozenH = $window.ActualHeight; $script:frozenTop = $window.Top
    $window.SizeToContent = 'Manual'; $window.Height = $script:frozenH
    $script:frozen = $true
  }
  # Room for the tallest this transition can get (now + every growth asked for).
  # (The timer that ends the freeze starts even if this fails, so the window is never left frozen.)
  try { Expand-Freeze ($root.DesiredSize.Height + $grow) }
  finally { $script:freezeTimer.Stop(); $script:freezeTimer.Interval = [TimeSpan]::FromMilliseconds([math]::Max(16, $script:animUntil - [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() + 80)); $script:freezeTimer.Start() }
}
function Expand-Freeze([double]$h) {
  $cur = $script:frozenTop + $script:freezeShift.Y   # where the content's top is drawn now
  $t = [math]::Min($script:frozenTop, (Get-HomeTopFor $h))
  $b = [math]::Max($script:frozenTop + $script:frozenH, (Get-HomeTopFor $h) + $h)
  if ($t -lt $script:frozenTop - 0.5) { $script:frozenH += $script:frozenTop - $t; $script:frozenTop = $t; $window.Top = $t }
  if ($b - $script:frozenTop -gt $script:frozenH + 0.5) { $script:frozenH = $b - $script:frozenTop }
  # Never past the screen: a see-through window taller than the screen can stop drawing altogether
  # (it went blank when it opened in the corner).
  $wa = Get-WorkArea
  if ($script:frozenTop -lt $wa.Top) { $script:frozenTop = $wa.Top; $window.Top = $wa.Top }
  if ($script:frozenTop + $script:frozenH -gt $wa.Bottom) { $script:frozenH = [math]::Max(40, $wa.Bottom - $script:frozenTop) }
  if ([math]::Abs($window.Height - $script:frozenH) -gt 0.5) { $window.Height = $script:frozenH }
  $script:freezeShift.Y = $cur - $script:frozenTop
}
function Update-FreezeShift {
  if (-not $script:frozen) { return }
  $h = $window.Content.DesiredSize.Height
  if ($h -gt $script:frozenH - 0.5) { $window.Content.Measure((New-Object System.Windows.Size($window.ActualWidth, [double]::PositiveInfinity))); $h = $window.Content.DesiredSize.Height; Expand-Freeze $h }
  $script:freezeShift.Y = (Get-HomeTopFor $h) - $script:frozenTop
}
function Exit-Freeze {
  $left = $script:animUntil - [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  if ($left -gt 0) { $script:freezeTimer.Interval = [TimeSpan]::FromMilliseconds($left + 80); return }
  $script:freezeTimer.Stop()
  if (-not $script:frozen) { return }
  try {
    $h = $window.Content.DesiredSize.Height
    $top = Get-HomeTopFor $h
    if ([math]::Abs($window.Top - $top) -gt 0.5) { $window.Top = $top }
  } finally {
    # Whatever happens above, the window sizes itself to its content again.
    $script:frozen = $false
    $script:freezeShift.Y = 0
    $window.SizeToContent = 'WidthAndHeight'
  }
  Set-WindowTop
}

# Animations started while a refresh (or a style switch) is busy wait until it has finished and a
# frame has been drawn, then start together. WPF times an animation from the last drawn frame, so one
# started 100 ms into a long refresh would already be 100 ms along when it is first seen: a jump.
# Until then the element holds its starting value ($from), so nothing flashes.
$script:animQueue = New-Object System.Collections.ArrayList
$script:easeTo = @{}   # element|property -> @(target, until) for running ease-outs (see Move-To)
$script:inView = $false
$script:animAfter = New-Object System.Collections.ArrayList   # things to start once the queued animations have (timers)
function Start-Anim($el, $prop, $anim, $from = $null) {
  if (-not $script:inView) { $el.BeginAnimation($prop, $anim); return }
  # A newer request for the same element and property replaces the waiting one (keeping the value
  # the element had before either of them).
  $prev = @($script:animQueue | Where-Object { [object]::ReferenceEquals($_[0], $el) -and $_[1] -eq $prop }) | Select-Object -First 1
  $held = $false; $old = $null
  if ($prev) { $held = $prev[3]; $old = $prev[4]; [void]$script:animQueue.Remove($prev) }
  if ($null -ne $from) {
    if (-not $held) { $old = $el.ReadLocalValue($prop); $held = $true }
    $el.BeginAnimation($prop, $null); $el.SetValue($prop, [double]$from)
  }
  [void]$script:animQueue.Add(@($el, $prop, $anim, $held, $old))
}
# Runs $sb now, or (during a refresh) right after the waiting animations start, so timers count from there.
function Add-AfterAnim([scriptblock]$sb) { if ($script:inView) { [void]$script:animAfter.Add($sb) } else { & $sb } }
# Measures with the waiting animations' starting values taken out (they aren't on screen yet).
function Invoke-Unheld([scriptblock]$sb) {
  $held = @($script:animQueue | Where-Object { $_[3] })
  $now0 = @(foreach ($it in $held) { $v = $it[0].ReadLocalValue($it[1]); if ($it[4] -eq [System.Windows.DependencyProperty]::UnsetValue) { $it[0].ClearValue($it[1]) } else { $it[0].SetValue($it[1], $it[4]) }; ,@($it, $v) })
  try { & $sb } finally { foreach ($p in @($now0)) { if ($p) { $p[0][0].SetValue($p[0][1], $p[1]) } } }
}
function Invoke-AnimQueue {
  if ($script:animQueue.Count -eq 0 -and $script:animAfter.Count -eq 0) { return }
  # Loaded priority: after the frame is drawn, but before any click is handled.
  [void]$window.Dispatcher.BeginInvoke([Action]{
    $q = @($script:animQueue); $script:animQueue.Clear()
    foreach ($it in $q) {
      try {
        # Give back the value it had before (often "automatic"), so a released animation ends right.
        if ($it[3]) { if ($it[4] -eq [System.Windows.DependencyProperty]::UnsetValue) { $it[0].ClearValue($it[1]) } else { $it[0].SetValue($it[1], $it[4]) } }
        $it[0].BeginAnimation($it[1], $it[2])
      } catch {}
    }
    $after = @($script:animAfter); $script:animAfter.Clear()
    foreach ($sb in $after) { try { & $sb } catch {} }
  }, [System.Windows.Threading.DispatcherPriority]::Loaded)
}
# Move-To for something refreshed every tick (the minimized bar's fill): asking again for the same
# place while it's still easing there would restart the ease-out and make it lurch, so that is skipped.
function Move-ToOnce($target, $prop, [double]$to, [int]$ms) {
  $k = '{0}|{1}' -f [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($target), $prop.Name
  $tn = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $last = $script:easeTo[$k]
  if ($last -and [math]::Abs($last[0] - $to) -lt 0.5 -and ($tn -lt $last[1] -or [math]::Abs([double]$target.GetValue($prop) - $to) -lt 0.5)) { return }
  $script:easeTo[$k] = @($to, ($tn + $ms + 50))
  Move-To $target $prop $to $ms
}
function Move-To($target, $prop, [double]$to, [int]$ms, [string]$ease = 'out', [int]$delay = 0) {
  if ($Snapshot -or $ms -le 0 -or -not $script:perf.anim) { $target.BeginAnimation($prop, $null); $target.SetValue($prop, $to); return }
  if ($ease -eq 'linear') {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation
    $a.To = $to
    $a.Duration = [System.Windows.Duration]([TimeSpan]::FromMilliseconds($ms))
  } else {
    $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
    $kt = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms))
    [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.SplineDoubleKeyFrame($to, $kt, $easeOut)))
  }
  [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, $script:perf.fps)
  if ($delay -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
  Start-Anim $target $prop $a
}

# Fade in, rising $rise pixels (cards, notices). 220ms ease-out.
function Show-Element($el, [double]$rise, [int]$delay = 0) {
  $el.BeginAnimation($P_Opacity, $null); $el.Opacity = 0
  Move-To $el $P_Opacity 1 220 'out' $delay
  $tt = $el.RenderTransform
  if ($tt -is [System.Windows.Media.TransformGroup]) { $tt = @($tt.Children | Where-Object { $_ -is [System.Windows.Media.TranslateTransform] })[0] }
  if ($tt -is [System.Windows.Media.TranslateTransform]) {
    if ($script:reduce -or $rise -eq 0) { Move-To $tt $P_Y 0 0 } else { $tt.BeginAnimation($P_Y, $null); $tt.Y = $rise; Move-To $tt $P_Y 0 220 'out' $delay }
  }
}

# Fills the step bar. Moving forward it glides linearly to where it will be a moment from now;
# a re-estimate pulls it back with an ease-out. $null means no estimate yet: a gentle pulse.
# ---------- reveal / fold ----------
# Parts that appear (a step's bar, the notice, a detail line, a new card) grow open: height and
# opacity animate together with the strong ease-out, so everything below slides down instead of
# jumping. Parts that go away fold closed the same way, then collapse. Saver mode stays instant.
$P_Height = [System.Windows.FrameworkElement]::HeightProperty
$script:folding = @{}

# Animates Height from -> to. $release: hand back to automatic height when done.
function Set-HeightAnim($el, [double]$from, [double]$to, [int]$ms, [bool]$release, [int]$delay = 0) {
  Set-PropAnim $el $P_Height $from $to $ms $release $delay
}
# Animates any size property from -> to with the strong ease-out, optionally after a delay (stagger).
function Set-PropAnim($el, $prop, [double]$from, [double]$to, [int]$ms, [bool]$release, [int]$delay = 0) {
  Set-AnimBusy ($ms + $delay) $(if ($prop -eq $P_Height) { $to - $from } else { 0 })
  $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
  if ($delay -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
  [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteDoubleKeyFrame($from, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::Zero))))
  $kt = [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms))
  [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.SplineDoubleKeyFrame($to, $kt, $easeOut)))
  if ($release) { $a.FillBehavior = [System.Windows.Media.Animation.FillBehavior]::Stop }
  [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, $script:perf.fps)
  Start-Anim $el $prop $a $from
}

# Height the element wants at its parent's width (without its margin).
function Get-NaturalHeight($el) {
  $pw = 0; if ($el.Parent -is [System.Windows.FrameworkElement]) { $pw = $el.Parent.ActualWidth }
  if ($pw -le 0) { $pw = 400 }
  # Its children may have just changed (shown, hidden, height animation removed): without this,
  # WPF hands back the size it measured last time.
  $el.InvalidateMeasure()
  if ($script:animQueue.Count) { Invoke-Unheld { $el.Measure((New-Object System.Windows.Size($pw, [double]::PositiveInfinity))) } }
  else { $el.Measure((New-Object System.Windows.Size($pw, [double]::PositiveInfinity))) }
  return [math]::Max(0, $el.DesiredSize.Height - $el.Margin.Top - $el.Margin.Bottom)
}

function Set-Shown($el, [bool]$show, [double]$now) {
  if ($script:skipShown) { return }   # a one-line row: its parts stay folded (they'd restart a grow every refresh)
  $id = [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($el)
  $folding = $script:folding.ContainsKey($id)
  $instant = $Snapshot -or -not $script:perf.anim
  if ($show) {
    if ($el.Visibility -eq 'Visible' -and -not $folding) { return }
    $from = if ($el.Visibility -eq 'Visible') { $el.ActualHeight } else { 0 }
    if ($folding) { $script:folding.Remove($id) }
    $el.Visibility = 'Visible'
    $el.BeginAnimation($P_Height, $null)
    if ($instant) { $el.BeginAnimation($P_Opacity, $null); $el.Opacity = 1; return }
    $el.ClipToBounds = $true
    $to = Get-NaturalHeight $el
    if ($from -eq 0) { $el.BeginAnimation($P_Opacity, $null); $el.Opacity = 0 }
    Set-HeightAnim $el $from $to 240 $true
    Move-To $el $P_Opacity 1 240
  } else {
    if ($el.Visibility -ne 'Visible' -or $folding) { return }
    if ($instant) { $el.Visibility = 'Collapsed'; return }
    $el.ClipToBounds = $true
    Set-HeightAnim $el $el.ActualHeight 0 180 $false
    Move-To $el $P_Opacity 0 160
    $script:folding[$id] = @{ el = $el; at = $now + 200 }
  }
}

# ---------- a finished card minimises, then leaves ----------
# When a chat finishes while other cards are on screen, its card holds for a moment (so "Finished"
# registers), then folds calmly into a one-line "done" row with the finished timeline as a thin
# line; the cards below glide up. After DONE_MS the row fades, shrinks slightly and collapses.
# If the chat starts working again, everything opens back up from wherever it is.
$easeSoft = New-Object System.Windows.Media.Animation.KeySpline(0.25, 0.1, 0.25, 1)   # calm "ease": starts moving at once, settles slowly
$P_Margin = [System.Windows.FrameworkElement]::MarginProperty
$P_ScaleY = [System.Windows.Media.ScaleTransform]::ScaleYProperty
$HOLD_MS = 1200; $FOLD_MS = 900
# Animates a double property from -> to with the soft curve.
function Set-SoftAnim($el, $prop, [double]$from, [double]$to, [int]$ms, [int]$delay = 0, [bool]$release = $false) {
  Set-AnimBusy ($ms + $delay) $(if ($prop -eq $P_Height) { $to - $from } else { 0 })
  $a = New-Object System.Windows.Media.Animation.DoubleAnimationUsingKeyFrames
  if ($delay -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
  [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.DiscreteDoubleKeyFrame($from, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::Zero))))
  [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.SplineDoubleKeyFrame($to, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms)), $easeSoft)))
  if ($release) { $a.FillBehavior = [System.Windows.Media.Animation.FillBehavior]::Stop }
  [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, $script:perf.fps)
  Start-Anim $el $prop $a $from
}
# Animates an element's top margin with the soft curve (so gaps close and open smoothly instead of snapping).
function Set-MarginTop($el, [double]$to, [int]$ms, [int]$delay = 0) {
  $m = $el.Margin
  $target = New-Object System.Windows.Thickness($m.Left, $to, $m.Right, $m.Bottom)
  if ($ms -le 0) { $el.BeginAnimation($P_Margin, $null); $el.Margin = $target; return }
  Set-AnimBusy ($ms + $delay) ($to - $m.Top)
  $a = New-Object System.Windows.Media.Animation.ThicknessAnimationUsingKeyFrames
  [void]$a.KeyFrames.Add((New-Object System.Windows.Media.Animation.SplineThicknessKeyFrame($target, [System.Windows.Media.Animation.KeyTime]::FromTimeSpan([TimeSpan]::FromMilliseconds($ms)), $easeSoft)))
  if ($delay -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($delay) }
  [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, $script:perf.fps)
  Start-Anim $el $P_Margin $a
}
function Get-FoldParts($card) { @($card.NowPanel, $card.JobHead, $card.TurnText, $card.TeamPanel, $card.BgPanel, $card.StepPanel, $card.Notice, $card.DetailPanel) }

# Folds a finished card into its one-line "done" row.
function Enter-Compact($card, [double]$now) {
  $card.compact = $true
  $parts = Get-FoldParts $card
  # A card that has never been on screen (a new chat in "Show only progress") has nothing to animate
  # from: fold it instantly, so it grows in at the slim row's height instead of full size first.
  $unseen = -not $card.root.IsLoaded -or $script:revealing   # (or it is being revealed from the slim bar)
  if ($unseen -or $Snapshot -or -not $script:perf.anim -or $script:reduce) {
    foreach ($p in $parts) { $p.BeginAnimation($P_Height, $null); $p.BeginAnimation($P_Opacity, $null); $p.Visibility = 'Collapsed' }
    $card.JobBarScale.BeginAnimation($P_ScaleY, $null); $card.JobBarScale.ScaleY = 0.25
    $card.JobPanel.Margin = '0,7,0,0'
    # Windows animations off: a quick fade instead of movement. Saver mode: instant.
    if ($script:reduce -and $script:perf.anim -and -not $Snapshot -and -not $unseen) { $card.root.BeginAnimation($P_Opacity, $null); $card.root.Opacity = 0; Move-To $card.root $P_Opacity 1 200 }
    $card.settleAt = 0
    return
  }
  # Every part above and below the timeline folds its own height and gap to zero on one curve, so
  # the timeline rises into place continuously and the card (and the cards below) follow on their own.
  $card.root.ClipToBounds = $true
  $card.foldMargins = @{}
  $i = 0
  # Details first, so the summary is the last thing to go.
  foreach ($p in @($card.DetailPanel, $card.StepPanel, $card.Notice, $card.BgPanel, $card.TeamPanel, $card.NowPanel, $card.JobHead, $card.TurnText)) {
    if ($p.Visibility -eq 'Visible') {
      $card.foldMargins[[System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($p)] = $p.Margin.Top
      $p.ClipToBounds = $true
      # The fade starts with the height and lasts longer, so the card never shows as an empty shell.
      Set-SoftAnim $p $P_Opacity $p.Opacity 0 ([int]($FOLD_MS * 0.6)) ([math]::Min(60, $i * 15))
      Set-SoftAnim $p $P_Height $p.ActualHeight 0 $FOLD_MS
      Set-MarginTop $p 0 $FOLD_MS
    }
    $i++
  }
  Set-MarginTop $card.JobPanel 7 $FOLD_MS
  Set-SoftAnim $card.JobBarScale $P_ScaleY $card.JobBarScale.ScaleY 0.25 $FOLD_MS
  $card.Clock.Opacity = 0.2; Move-To $card.Clock $P_Opacity 1 260 'out' 140
  $card.settleAt = $now + $FOLD_MS + 200   # (slack: the fold may start a moment later, see Start-Anim)
}
# Once the fold has finished: collapse the folded parts and hand the height back to layout.
function Complete-Compact($card) {
  $card.settleAt = 0
  # The folded parts are already 0 tall with no gap: collapsing them now changes nothing on screen.
  foreach ($p in (Get-FoldParts $card)) { $p.Visibility = 'Collapsed' }
}
# A minimised card whose chat started working again opens back up from where it is.
function Exit-Compact($card) {
  $card.compact = $false; $card.settleAt = 0
  $script:skipShown = $false   # its parts open again from here (see Set-Shown)
  $root = $card.root
  $from = $root.ActualHeight
  # Give the parts their height and gap back, growing from zero on the same curve as the fold, so the
  # timeline moves down smoothly instead of being pushed out of view; the card glides open (Complete-Expand).
  $instant = $script:revealing -or -not $script:perf.anim -or $script:reduce   # revealed from the slim bar: no glide
  $ms = if (-not $instant) { 300 } else { 0 }
  foreach ($p in (Get-FoldParts $card)) {
    $p.BeginAnimation($P_Height, $null)
    $key = [System.Runtime.CompilerServices.RuntimeHelpers]::GetHashCode($p)
    if ($card.foldMargins -and $card.foldMargins.ContainsKey($key)) { Set-MarginTop $p $card.foldMargins[$key] $ms }
  }
  Set-MarginTop $card.JobPanel 9 $ms
  foreach ($p in @($card.NowPanel, $card.JobHead, $card.TurnText)) {
    $p.Visibility = 'Visible'
    if ($ms -gt 0) { $p.ClipToBounds = $true; Set-SoftAnim $p $P_Height 0 (Get-NaturalHeight $p) $ms 0 $true }
  }
  $i = 0
  foreach ($p in (Get-FoldParts $card)) {
    $p.BeginAnimation($P_Opacity, $null)
    if (-not $instant) { $p.Opacity = 0; Move-To $p $P_Opacity 1 200 'out' (80 + $i * 40) } else { $p.Opacity = 1 }
    $i++
  }
  if (-not $instant) { Set-SoftAnim $card.JobBarScale $P_ScaleY $card.JobBarScale.ScaleY 1 300 } else { $card.JobBarScale.BeginAnimation($P_ScaleY, $null); $card.JobBarScale.ScaleY = 1 }
  $card.Clock.FontWeight = 'SemiBold'; $card.Clock.MaxWidth = [double]::PositiveInfinity
  if (-not $instant) { $card.Clock.Opacity = 0.2; Move-To $card.Clock $P_Opacity 1 260 } else { $card.Clock.BeginAnimation($P_Opacity, $null); $card.Clock.Opacity = 1 }
  $card.expandFrom = if (-not $instant) { $from } else { -1 }
}
# Called after the card's content is filled in: glide from the old height to the new natural one.
function Complete-Expand($card) {
  if ($null -eq $card.expandFrom) { return }
  $from = $card.expandFrom; $card.expandFrom = $null
  $root = $card.root; $root.BeginAnimation($P_Height, $null)
  if ($from -lt 0) { return }
  $root.ClipToBounds = $true
  Set-SoftAnim $root $P_Height $from (Get-NaturalHeight $root) 300 0 $true   # same curve as the parts inside
}
# A card whose chat is no longer shown: fade, shrink a little from the top edge, and collapse
# (with the gap above it), slower and gentler than a snap. Returns ms until it can be removed.
function Start-Leave($card) {
  $root = $card.root
  if ($Snapshot -or -not $script:perf.anim) { $root.Opacity = 0; return 0 }
  if ($script:reduce) { Move-To $root $P_Opacity 0 300; return 320 }
  $full = -not $card.compact
  $root.ClipToBounds = $true
  Set-SoftAnim $root $P_Opacity $root.Opacity 0 420
  Set-SoftAnim $card.scale $P_ScaleX $card.scale.ScaleX 0.96 520
  Set-SoftAnim $card.scale $P_ScaleY $card.scale.ScaleY 0.96 520
  $root.BeginAnimation($P_Height, $null)
  # The row is mostly gone before the cards below start to move up.
  Set-SoftAnim $root $P_Height $root.ActualHeight 0 $(if ($full) { 600 } else { 540 }) 140
  Set-MarginTop $root 0 $(if ($full) { 600 } else { 540 }) 140
  return $(if ($full) { 780 } else { 720 })
}
# A leaving card whose chat came back: open back up from its current size, not from zero.
function Stop-Leave($card) {
  $root = $card.root
  $from = $root.ActualHeight
  $root.BeginAnimation($P_Height, $null)
  if (-not $script:perf.anim) { $root.BeginAnimation($P_Opacity, $null); $root.Opacity = 1; $card.scale.ScaleX = 1; $card.scale.ScaleY = 1; Set-MarginTop $root 10 0; return }
  Move-To $root $P_Opacity 1 280   # takes over from the current (fading) value: no flash
  Move-To $card.scale $P_ScaleX 1 280; Move-To $card.scale $P_ScaleY 1 280
  Set-MarginTop $root 10 280
  $card.expandFrom = $from
}

# Collapses parts whose fold has finished.
function Complete-Folds([double]$now) {
  foreach ($k in @($script:folding.Keys)) {
    $f = $script:folding[$k]
    if ($now -ge $f.at) { $f.el.Visibility = 'Collapsed'; $f.el.BeginAnimation($P_Height, $null); $script:folding.Remove($k) }
  }
}

function Set-StepFill($card, $pct, $pctAhead) {
  $fill = $card.StepFill
  $w = $card.StepTrack.ActualWidth; if ($w -le 0) { $w = 384 }
  if ($null -eq $pct) {
    if (-not $card.pulsing) {
      $fill.BeginAnimation($P_Width, $null); $fill.Width = $w
      if ($Snapshot -or $script:reduce -or -not $script:perf.anim) { $fill.Opacity = 0.5 } else {
        $pulse = New-Object System.Windows.Media.Animation.DoubleAnimation(0.25, 0.75, [System.Windows.Duration]([TimeSpan]::FromMilliseconds(900)))
        $pulse.AutoReverse = $true; $pulse.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $pulse.EasingFunction = New-Object System.Windows.Media.Animation.SineEase
        [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($pulse, [math]::Min(30, $script:perf.fps))
        $fill.BeginAnimation($P_Opacity, $pulse)
      }
      $card.pulsing = $true
    }
    return
  }
  if ($card.pulsing) { $fill.BeginAnimation($P_Opacity, $null); $fill.Opacity = 1; $fill.BeginAnimation($P_Width, $null); $fill.Width = 0; $card.pulsing = $false; $card.lastPct = 0 }
  $px = { param($p) [math]::Max(0, [math]::Min($w, $w * [double]$p / 100)) }
  if ([double]$pct + 0.5 -lt $card.lastPct) {
    Move-To $fill $P_Width (& $px $pct) 350 'out'      # re-estimated: visibly pulled back
    $card.lastPct = [double]$pct
  } else {
    Move-To $fill $P_Width (& $px $pctAhead) $LEAD 'linear'
    $card.lastPct = [double]$pctAhead
  }
}

# ---------- text that wraps well ----------
# Status lines are phrases joined by "  ·  ". Each phrase is kept whole (non-breaking spaces), so a
# line only ever wraps between phrases: no "(usually" on one line and "59s)" alone on the next.
$NBSP = [string][char]0xA0
function Join-Phrases([string]$s) { (($s -split '  ·  ') | ForEach-Object { $_.Trim() -replace ' ', $NBSP }) -join '  ·  ' }
# Sentences: keep (bracketed bits) whole and never leave the last word alone on a line.
function Format-NoWidow([string]$s) {
  $s = [regex]::Replace($s, '\([^)]*\)', [System.Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Value -replace ' ', $NBSP })
  $i = $s.LastIndexOf(' ')
  if ($i -gt 0) { $s = $s.Substring(0, $i) + $NBSP + $s.Substring($i + 1) }
  return $s
}

# Adaptive estimates, kept per step id / turn id while the window runs.
$script:est = @{}
# Returns the current estimate (ms) for an id, raising it when the work runs past it.
function Get-Estimate($card, [string]$id, [double]$spent, $base, [string]$label, [double]$now) {
  if ($null -eq $base -or [double]$base -lt 1500) { return $null }
  if (-not $script:est.ContainsKey($id)) { $script:est[$id] = @{ value = [double]$base; original = [double]$base; bumps = 0 } }
  $e = $script:est[$id]
  if ($spent -ge $e.value * 0.95) {
    $old = $e.value
    $e.value = $spent * 1.35 + 3000
    $e.bumps++
    if ($label) {
      $card.noticeInfo = @{
        text  = (Format-NoWidow ('↻ {0} is running long (usually {3}). Added +{1}, about{4}{2}{4}left{4}now.' -f $label, (Format-Ms ($e.value - $old)), (Format-Ms ($e.value - $spent)), (Format-Ms $e.original), [char]0xA0))
        until = $now + 7000
      }
    }
  }
  return $e.value
}

# Builds timeline segments and activity rows for one turn.
function Get-Timeline($s, [double]$startAt, [double]$endAt, [double]$now, [bool]$running) {
  $items = @()
  foreach ($l in (Get-List $s.log)) { $items += [pscustomobject]@{ start = [double]$l.startedAt; end = [double]$l.endedAt; cat = $l.cat; label = $l.label; detail = $l.detail; ok = $l.ok; live = $false; id = ''; base = $null; agent = [bool]$l.agent; paused = [math]::Max(0.0, [double](Get-Finite $l.pausedMs)) } }
  if ($running -and $s.steps) {
    foreach ($p in $s.steps.PSObject.Properties) {
      $st = $p.Value
      $items += [pscustomobject]@{ start = [double]$st.startedAt; end = $now; cat = $st.cat; label = $st.label; detail = $st.detail; ok = $true; live = $true; id = $p.Name; base = $st.estimateMs; agent = [bool]$st.agent; paused = [math]::Max(0.0, [double](Get-Finite $st.pausedMs)); helper = [bool]($st.by -or $st.agent) }
    }
  }
  $items = @($items | Sort-Object start)
  $segs = @(); $rows = @(); $cursor = $startAt
  foreach ($it in $items) {
    if ($it.start - $cursor -gt 800) {
      $segs += [pscustomobject]@{ start = $cursor; end = $it.start; cat = 'think' }
      if ($it.start - $cursor -gt 1500) { $rows += [pscustomobject]@{ start = $cursor; end = $it.start; cat = 'think'; label = 'Thinking / planning'; detail = ''; ok = $true; live = $false; id = '' } }
    }
    $st = [math]::Max($it.start, $cursor)
    if ($it.end -gt $st) { $segs += [pscustomobject]@{ start = $st; end = $it.end; cat = $it.cat } }
    $rows += $it
    $cursor = [math]::Max($cursor, $it.end)
  }
  $hasLive = @($items | Where-Object { $_.live }).Count -gt 0
  if (-not $hasLive -and $endAt - $cursor -gt 800) {
    $segs += [pscustomobject]@{ start = $cursor; end = $endAt; cat = 'think' }
    $label = if ($running) { 'Thinking / writing the reply' } else { 'Writing the reply' }
    $rows += [pscustomobject]@{ start = $cursor; end = $endAt; cat = 'think'; label = $label; detail = ''; ok = $true; live = $running; id = '' }
  }
  return @{ segs = $segs; rows = $rows; items = $items }
}

# Draws the timeline. Segments are kept between refreshes and moved with transforms (scale + slide),
# never rebuilt. A segment still running ($liveAt) is aimed $LEAD ms ahead so it grows steadily;
# when the job is re-estimated ($bump) everything eases into its new, shorter place.
function Draw-Segments($card, $segs, [double]$startAt, [double]$scale, [double]$liveAt = 0, [bool]$bump = $false) {
  $w = $card.Seg.ActualWidth; if ($w -le 0) { $w = 384 }
  if ([math]::Abs($w - $card.segW) -gt 0.5) {
    # Rounded ends, matching the track.
    $card.Seg.Clip = New-Object System.Windows.Media.RectangleGeometry((New-Object System.Windows.Rect(0, 0, $w, 12)), 5, 5)
    $card.segW = $w
  }
  $kids = $card.Seg.Children
  $i = 0
  foreach ($sg in $segs) {
    $end = [double]$sg.end
    $isLive = ($liveAt -gt 0 -and $end -ge $liveAt - 1)
    if ($isLive) { $end += $LEAD }
    $x = [math]::Min($w, ($sg.start - $startAt) / $scale * $w)
    $len = [math]::Min([math]::Max(2, ($end - $sg.start) / $scale * $w), [math]::Max(0, $w - $x))
    if ($i -lt $kids.Count) {
      $r = $kids[$i]
    } else {
      $r = New-Object System.Windows.Shapes.Rectangle
      $r.Width = 1; $r.Height = 12
      $tg = New-Object System.Windows.Media.TransformGroup
      $sc = New-Object System.Windows.Media.ScaleTransform(0, 1)
      $tr = New-Object System.Windows.Media.TranslateTransform($x, 0)
      [void]$tg.Children.Add($sc); [void]$tg.Children.Add($tr)
      $r.RenderTransform = $tg
      [void]$kids.Add($r)
    }
    $r.Fill = Get-CatBrush $sg.cat
    # Thinking time is drawn as a thinner band, so it reads as "time spent", not empty track.
    if ($sg.cat -eq 'think') { $r.Height = 6; [System.Windows.Controls.Canvas]::SetTop($r, 3) }
    else { $r.Height = 12; [System.Windows.Controls.Canvas]::SetTop($r, 0) }
    $sc = $r.RenderTransform.Children[0]; $tr = $r.RenderTransform.Children[1]
    # Nothing moved since last time: leave it alone (no animation, no redraw).
    $key = '{0:F1}|{1:F1}' -f $x, $len
    if ($r.Tag -eq $key) { $i++; continue }
    $r.Tag = $key
    if ($bump) {
      Move-To $sc $P_ScaleX $len 350 'out'; Move-To $tr $P_X $x 350 'out'
    } elseif ($isLive -or $liveAt -gt 0) {
      Move-To $sc $P_ScaleX $len $LEAD 'linear'; Move-To $tr $P_X $x $LEAD 'linear'
    } else {
      Move-To $sc $P_ScaleX $len 250 'out'; Move-To $tr $P_X $x 250 'out'
    }
    $i++
  }
  while ($kids.Count -gt $i) { $kids.RemoveAt($kids.Count - 1) }
}

# The activity list is rebuilt only when its rows change (a step starts, ends or fails);
# otherwise only the durations are updated in place. A newly added top row fades in.
function Draw-Activity($card, $rows, [int]$max) {
  $show = @($rows | Sort-Object start -Descending | Select-Object -First $max)
  $durText = {
    param($row)
    # A step's time leaves out any wait for your OK (finished, and the one going on now).
    $spent = $row.end - $row.start
    # (A background helper keeps working while Claude waits, so its time keeps running.)
    if ($row.PSObject.Properties['paused']) { $spent -= [double]$row.paused; if ($row.live -and -not $row.helper) { $spent -= [double]$card.waitNow } }
    $spent = [math]::Max(0.0, $spent)
    if ($row.live -and $row.id -and $script:est.ContainsKey($row.id)) { '{0} / ~{1}' -f (Format-Ms $spent), (Format-Ms $script:est[$row.id].value) } else { Format-Ms $spent }
  }
  $sig = $script:themeName + '|' + (($show | ForEach-Object { '{0}/{1}/{2}/{3}/{4}/{5}' -f $_.start, $_.cat, $_.label, $_.detail, $_.ok, $_.live }) -join ';')
  if ($sig -eq $card.actSig -and $card.durs) {
    for ($i = 0; $i -lt $show.Count; $i++) { $card.durs[$i].Text = & $durText $show[$i] }
    return
  }
  $firstBuild = -not $card.actSig
  $newTop = ($card.actSig -and $show.Count -gt 0 -and [double]$show[0].start -ne $card.actTop)
  $card.actSig = $sig
  $card.actTop = if ($show.Count -gt 0) { [double]$show[0].start } else { 0 }
  $card.durs = New-Object System.Collections.ArrayList
  $card.Activity.Children.Clear()
  foreach ($row in $show) {
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = '0,1,0,1'
    foreach ($wd in 'Auto','*','Auto') { $c = New-Object System.Windows.Controls.ColumnDefinition; $c.Width = $wd; [void]$g.ColumnDefinitions.Add($c) }
    $mark = New-Object System.Windows.Controls.TextBlock
    $mark.Width = 18; $mark.FontSize = 11; $mark.FontFamily = 'Segoe UI Symbol'; $mark.VerticalAlignment = 'Center'
    if ($row.live) { $mark.Text = '▶'; $mark.Foreground = Get-CatBrush $row.cat }
    elseif ($row.ok -eq $false) { $mark.Text = '✗'; $mark.Foreground = $script:T.fail }
    elseif ($row.cat -eq 'think') { $mark.Text = '●'; $mark.FontSize = 8; $mark.Foreground = Get-CatBrush 'think' }
    else { $mark.Text = '✓'; $mark.Foreground = Get-CatBrush $row.cat }
    $txt = New-Object System.Windows.Controls.TextBlock
    $txt.FontFamily = 'Segoe UI'; $txt.FontSize = 11.5; $txt.TextTrimming = 'CharacterEllipsis'; $txt.VerticalAlignment = 'Center'
    $txt.Foreground = if ($row.live) { $script:T.text } else { $script:T.sub }
    $txt.Text = if ($row.detail) { "$($row.label)  ·  $($row.detail)" } else { $row.label }
    $dur = New-Object System.Windows.Controls.TextBlock
    $dur.FontFamily = 'Segoe UI'; $dur.FontSize = 11; [System.Windows.Documents.Typography]::SetNumeralAlignment($dur, 'Tabular'); $dur.MinWidth = 64; $dur.TextAlignment = 'Right'; $dur.Margin = '8,0,0,0'; $dur.VerticalAlignment = 'Center'
    $dur.Foreground = $script:T.muted
    $dur.Text = & $durText $row
    [void]$card.durs.Add($dur)
    [System.Windows.Controls.Grid]::SetColumn($txt, 1); [System.Windows.Controls.Grid]::SetColumn($dur, 2)
    [void]$g.Children.Add($mark); [void]$g.Children.Add($txt); [void]$g.Children.Add($dur)
    [void]$card.Activity.Children.Add($g)
  }
  if ($newTop -and $card.Activity.Children.Count -gt 0) { Show-Element $card.Activity.Children[0] 0 }
  # Stagger: on a card's first appearance its rows fade in one after another, 40ms apart.
  if ($firstBuild -and $script:perf.anim -and -not $Snapshot) {
    for ($r = 0; $r -lt $card.Activity.Children.Count; $r++) { Show-Element $card.Activity.Children[$r] 3 (120 + $r * 40) }
  }
  $card.DetailPanel.Visibility = if ($prefs.details -and $show.Count -gt 0) { 'Visible' } else { 'Collapsed' }
}

# ---------- Team view: what each helper agent (subagent) is doing ----------
# role (set by hook.js) -> colour (a step category), icon (Segoe MDL2 Assets) and words.
$ROLES = @{
  design   = @{ cat = 'render'; icon = [char]0xE790; now = 'is designing';   done = 'finished designing' }
  review   = @{ cat = 'web';    icon = [char]0xE7B3; now = 'is checking';    done = 'finished checking' }
  test     = @{ cat = 'run';    icon = [char]0xEBE8; now = 'is testing';     done = 'finished testing' }
  plan     = @{ cat = 'agent';  icon = [char]0xE8FD; now = 'is planning';    done = 'finished planning' }
  research = @{ cat = 'read';   icon = [char]0xE721; now = 'is researching'; done = 'finished researching' }
  write    = @{ cat = 'edit';   icon = [char]0xE70F; now = 'is writing';     done = 'finished writing' }
  build    = @{ cat = 'edit';   icon = [char]0xE943; now = 'is building';    done = 'finished building' }
  security = @{ cat = 'run';    icon = [char]0xE72E; now = 'is securing';    done = 'finished securing' }
  manage   = @{ cat = 'agent';  icon = [char]0xE716; now = 'is coordinating'; done = 'finished coordinating' }
  game     = @{ cat = 'render'; icon = [char]0xE7FC; now = 'is making the game'; done = 'finished the game work' }
  academic = @{ cat = 'read';   icon = [char]0xE8F1; now = 'is studying';    done = 'finished studying' }
  teach    = @{ cat = 'read';   icon = [char]0xE7BE; now = 'is teaching';    done = 'finished teaching' }
  data     = @{ cat = 'web';    icon = [char]0xE9D2; now = 'is analysing';   done = 'finished analysing' }
  ops      = @{ cat = 'run';    icon = [char]0xE753; now = 'is deploying';   done = 'finished deploying' }
  marketing = @{ cat = 'render'; icon = [char]0xE789; now = 'is promoting';  done = 'finished promoting' }
  other    = @{ cat = 'agent';  icon = [char]0xE99A; now = 'is working';     done = 'finished' }
}
$MAX_TEAM = 5
function Get-AgentName([string]$t) {
  switch -CaseSensitive ($t) { 'general-purpose' { return 'Helper' } 'Explore' { return 'Explorer' } 'Plan' { return 'Planner' } }
  # "security-reviewer" -> "Security reviewer"; names with capitals ("UI Finish-Gate Reviewer") stay as they are.
  $t = $t -replace '_+', ' '
  if ($t -cnotmatch '[A-Z]') { $t = $t -replace '-+', ' ' }
  $t = $t.Trim()
  if (-not $t) { return 'Helper' }
  $t.Substring(0, 1).ToUpper() + $t.Substring(1)
}
# The helpers of this job, oldest first, each with its live step and how many steps it has done.
function Get-Team($s, [double]$now, [bool]$running) {
  $members = @(); $live = @(); $done = @{}
  foreach ($l in (Get-List $s.log)) {
    if ($l.by) { $done[[string]$l.by] = 1 + [int]$done[[string]$l.by] }
    if ($l.agent) { $members += [pscustomobject]@{ id = [string]$l.agent; v = $l; start = [double]$l.startedAt; end = [double]$l.endedAt; live = $false } }
  }
  if ($running -and $s.steps) {
    foreach ($p in $s.steps.PSObject.Properties) {
      $v = $p.Value
      if ($v.agent) { $members += [pscustomobject]@{ id = [string]$v.agent; v = $v; start = [double]$v.startedAt; end = $now; live = $true } }
      elseif ($v.by) { $live += $v }
    }
  }
  $members = @($members | Sort-Object start | Select-Object -Last $MAX_TEAM)
  foreach ($m in $members) {
    $who = if ($m.v.who) { [string]$m.v.who } elseif ([string]$m.v.label -match '\((.+)\)$') { $Matches[1] } else { '' }
    $role = if ($ROLES.ContainsKey([string]$m.v.role)) { [string]$m.v.role } else { 'other' }
    $cur = @($live | Where-Object { $_.by -eq $m.id } | Sort-Object { [double]$_.startedAt } -Descending | Select-Object -First 1)
    $m | Add-Member -NotePropertyMembers @{ name = Get-AgentName $who; role = $role; task = [string]$m.v.detail; ok = ($m.v.ok -ne $false); cur = $(if ($cur.Count) { $cur[0] } else { $null }); steps = [math]::Max([int]$done[$m.id], [int]($m.v.done -as [int])) }
  }
  return $members
}
function New-Text([string]$text, [double]$size, $brush) {
  $t = New-Object System.Windows.Controls.TextBlock
  $t.Text = $text; $t.FontFamily = 'Segoe UI'; $t.FontSize = $size; $t.Foreground = $brush; $t.TextTrimming = 'CharacterEllipsis'
  $t
}
# Draws the team as a vertical pipeline: a role icon per helper, joined by a line in start order.
# Rebuilt only when something changes; otherwise only the timers are updated.
function Draw-Team($card, $s, [double]$now, [bool]$running) {
  $team = @(Get-Team $s $now $running)
  if ($team.Count -eq 0) { $card.TeamPanel.Visibility = 'Collapsed'; $card.teamSig = $null; return }
  $card.TeamPanel.Visibility = 'Visible'
  $working = @($team | Where-Object { $_.live }).Count
  $head = 'TEAM  ·  ' + $(if ($team.Count -eq 1) { '1 helper agent' } else { "$($team.Count) helper agents" })
  if ($working -and $working -lt $team.Count) { $head += "  ·  $working working" }
  $card.TeamHead.Text = $head
  $timeOf = { param($m) $(if ($m.live) { Format-Ms ($now - $m.start) } else { Format-Ms ($m.end - $m.start) }) }
  $sig = $script:themeName + '|' + (($team | ForEach-Object { '{0}/{1}/{2}/{3}/{4}/{5}' -f $_.id, $_.live, $_.ok, $_.steps, $(if ($_.cur) { $_.cur.label + $_.cur.detail } else { '' }), $_.task }) -join ';')
  if ($sig -eq $card.teamSig -and $card.teamDurs) {
    for ($i = 0; $i -lt $team.Count; $i++) { $card.teamDurs[$i].Text = & $timeOf $team[$i] }
    return
  }
  $card.teamSig = $sig
  $card.teamDurs = New-Object System.Collections.ArrayList
  $card.Team.Children.Clear()
  for ($i = 0; $i -lt $team.Count; $i++) {
    $m = $team[$i]; $r = $ROLES[$m.role]; $rb = Get-CatBrush $r.cat
    $g = New-Object System.Windows.Controls.Grid
    foreach ($wd in 'Auto', '*', 'Auto') { $c = New-Object System.Windows.Controls.ColumnDefinition; $c.Width = $wd; [void]$g.ColumnDefinitions.Add($c) }

    # Rail: the node, and a line down to the next helper.
    $rail = New-Object System.Windows.Controls.Grid
    $rail.Width = 24
    if ($i -lt $team.Count - 1) {
      $line = New-Object System.Windows.Shapes.Rectangle
      $line.Width = 2; $line.Fill = $script:T.divider; $line.HorizontalAlignment = 'Center'; $line.Margin = '0,24,0,-2'
      [void]$rail.Children.Add($line)
    }
    $node = New-Object System.Windows.Controls.Border
    $node.Width = 24; $node.Height = 24; $node.CornerRadius = 12; $node.VerticalAlignment = 'Top'; $node.BorderThickness = 1.5
    $glyph = New-Object System.Windows.Controls.TextBlock
    $glyph.FontFamily = 'Segoe MDL2 Assets'; $glyph.FontSize = 11; $glyph.HorizontalAlignment = 'Center'; $glyph.VerticalAlignment = 'Center'
    $tint = $rb.Clone(); $tint.Opacity = 0.18
    if ($m.live) { $node.Background = $tint; $node.BorderBrush = $rb; $glyph.Text = $r.icon; $glyph.Foreground = $rb }
    elseif (-not $m.ok) { $node.Background = $tint; $node.BorderBrush = $script:T.fail; $glyph.Text = [char]0xE711; $glyph.Foreground = $script:T.fail }
    else { $node.Background = $tint; $node.BorderBrush = $script:T.done; $glyph.Text = [char]0xE73E; $glyph.Foreground = $script:T.done }
    $node.Child = $glyph
    [void]$rail.Children.Add($node)

    # Who is doing what, the task, and the step it is on now.
    $body = New-Object System.Windows.Controls.StackPanel
    $body.Margin = '9,2,0,10'
    $l1 = New-Text '' 12 $script:T.text
    $nameRun = New-Object System.Windows.Documents.Run($m.name); $nameRun.FontWeight = 'SemiBold'
    $verbRun = New-Object System.Windows.Documents.Run('  ' + $(if ($m.live) { $r.now } elseif (-not $m.ok) { 'stopped with an error' } else { $r.done }))
    $verbRun.Foreground = if ($m.live) { $rb } else { $script:T.sub }
    [void]$l1.Inlines.Add($nameRun); [void]$l1.Inlines.Add($verbRun)
    [void]$body.Children.Add($l1)
    if ($m.task) { $t2 = New-Text $m.task 11.5 $script:T.sub; $t2.Margin = '0,1,0,0'; [void]$body.Children.Add($t2) }
    if ($m.live) {
      if ($m.cur) {
        $what = ([string]$m.cur.label -replace '^.*? › ', '') + $(if ($m.cur.detail) { "  ·  $($m.cur.detail)" } else { '' })
        $t3 = New-Text ('▶  ' + $what) 11 (Get-CatBrush $m.cur.cat)
      } else { $t3 = New-Text 'thinking…' 11 $script:T.muted }
      $t3.Margin = '0,2,0,0'; [void]$body.Children.Add($t3)
    } elseif ($m.steps) {
      $t3 = New-Text $(if ($m.steps -eq 1) { '1 step' } else { "$($m.steps) steps" }) 11 $script:T.muted
      $t3.Margin = '0,1,0,0'; [void]$body.Children.Add($t3)
    }
    $dur = New-Text (& $timeOf $m) 11 $script:T.muted
    [System.Windows.Documents.Typography]::SetNumeralAlignment($dur, 'Tabular'); $dur.Margin = '8,4,0,0'; $dur.VerticalAlignment = 'Top'
    [void]$card.teamDurs.Add($dur)
    [System.Windows.Controls.Grid]::SetColumn($body, 1); [System.Windows.Controls.Grid]::SetColumn($dur, 2)
    [void]$g.Children.Add($rail); [void]$g.Children.Add($body); [void]$g.Children.Add($dur)
    [void]$card.Team.Children.Add($g)
  }
}

# Fills one card for a chat that is working.
function Update-ActiveCard($card, $sid, $s, [double]$now, [int]$maxRows) {
  [void](Update-BgPanel $card $s $now)
  # Working again (or "Show only progress" turned off): open the card back up.
  if ($card.compact -and -not $prefs.progressOnly) { Exit-Compact $card }
  $card.finSeen = $null
  $card.Clock.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMain')
  $t0 = [double]$s.turnStartedAt
  # "Needs you": Claude is waiting for your OK. The job's clock stops at that moment, and time spent
  # waiting (now or earlier in this job) never counts as work, so the estimate doesn't run on.
  $nySince = Get-WaitSince $s $now
  $tnow = if ($nySince) { [math]::Min($now, $nySince) } else { $now }
  $waitNow = if ($nySince) { [math]::Max(0.0, $now - $nySince) } else { 0.0 }
  $paused = [math]::Max(0.0, [double](Get-Finite $s.pausedMs))
  $spent = [math]::Max(0.0, $tnow - $t0 - $paused)
  $card.waitNow = $waitNow
  $tl = Get-Timeline $s $t0 $now $now $true
  $live = @($tl.items | Where-Object { $_.live } | Sort-Object start -Descending)

  $card.Dot.Fill = $script:T.accent
  $card.Chat.Text = Get-ChatName $s
  $card.Clock.Text = Format-Ms $spent

  $stepRemaining = 0
  if ($live.Count -gt 0) {
    $st = $live[0]
    $stepSpent = [math]::Max(0.0, $(if ($st.helper) { $now } else { $tnow }) - $st.start - $st.paused)   # helpers keep working while Claude waits
    $card.NowLabel.Text = if ($live.Count -gt 1) { "$($st.label)   (+$($live.Count - 1) more in parallel)" } else { $st.label }
    $card.NowLabel.Foreground = Get-CatBrush $st.cat
    $card.NowDetail.Text = $st.detail
    Set-Shown $card.NowDetail ([bool]$st.detail) $now
    Set-Shown $card.StepPanel $true $now
    $card.StepFill.Background = Get-CatBrush $st.cat
    $card.StepHead.Text = 'THIS STEP  ·  ' + (Get-CatName $st.cat).ToUpper()
    $stepEst = Get-Estimate $card $st.id $stepSpent $st.base $st.label $now
    if ($null -eq $stepEst) {
      Set-StepFill $card $null $null; $card.StepPct.Text = ''
      $card.StepText.Text = Join-Phrases ('{0} elapsed  ·  first time for this kind of step  ·  learning' -f (Format-Ms $stepSpent))
    } else {
      $pct = [math]::Min(99, $stepSpent / $stepEst * 100)
      $pctAhead = if ($Snapshot) { $pct } else { [math]::Min(99, ($stepSpent + $LEAD) / $stepEst * 100) }   # a still image shows the bar exactly at its number
      Set-StepFill $card $pct $pctAhead
      $card.StepPct.Text = ('{0}%' -f [math]::Floor($pct))
      $stepRemaining = $stepEst - $stepSpent
      $e = $script:est[$st.id]
      $extra = if ($e.bumps -gt 0) { ('  ·  re-estimated {0}x (usually {1})' -f $e.bumps, (Format-Ms $e.original)) } else { ('  ·  usually {0}' -f (Format-Ms $e.original)) }
      $card.StepText.Text = Join-Phrases ('{0} elapsed  ·  about {1} left{2}' -f (Format-Ms $stepSpent), (Format-Ms $stepRemaining), $extra)
    }
  } else {
    $card.NowLabel.Text = 'Thinking / writing the reply'
    $card.NowLabel.Foreground = $script:T.text
    Set-Shown $card.NowDetail $false $now
    Set-Shown $card.StepPanel $false $now
  }
  $card.NowPanel.Visibility = 'Visible'

  # Whole job
  $turnKey = "$sid-turn-$t0"
  $turnEst = Get-Estimate $card $turnKey $spent $s.turnEstimateMs $null $now
  if ($null -ne $turnEst -and $spent + $stepRemaining + 2000 -gt $turnEst) {
    # The current step alone needs more time than the job estimate has left: grow the job estimate.
    $turnEst = $spent + $stepRemaining + 2000
    $script:est[$turnKey].value = $turnEst
  }
  if ($null -eq $turnEst) {
    Draw-Segments $card $tl.segs $t0 ([math]::Max(($now - $t0 + $LEAD) * 1.15, 1000)) $now
    $card.lastScale = 0
    $card.jobPct = $null; $card.jobPctAhead = $null; $card.jobLeft = $null; $card.jobSpent = $spent
    $card.TurnPct.Text = ''
    $card.TurnText.Text = Join-Phrases ('{0} elapsed  ·  {1} steps done  ·  no estimate yet, it learns from each job' -f (Format-Ms $spent), (Get-List $s.log).Count)
  } else {
    $bump = ($card.lastScale -gt 0 -and $turnEst -gt $card.lastScale * 1.02)
    Draw-Segments $card $tl.segs $t0 ($turnEst + $paused + $waitNow) $now $bump
    $card.lastScale = $turnEst
    $pct = [math]::Min(99, $spent / $turnEst * 100)
    $card.jobPct = $pct; $card.jobLeft = $turnEst - $spent; $card.jobSpent = $spent
    $card.jobPctAhead = if ($nySince) { $pct } else { [math]::Min(99, ($spent + $LEAD) / $turnEst * 100) }   # no easing ahead while paused
    $card.TurnPct.Text = ('{0}%' -f [math]::Floor($pct))
    $te = $script:est[$turnKey]
    $note = if ($te.bumps -gt 0 -or $turnEst -gt $te.original + 1000) { ('  ·  re-estimated (usually {0})' -f (Format-Ms $te.original)) } else { '' }
    $card.TurnText.Text = Join-Phrases ('{0} elapsed  ·  about {1} left  ·  {2} steps done{3}' -f (Format-Ms $spent), (Format-Ms ($turnEst - $spent)), (Get-List $s.log).Count, $note)
  }
  # Helper agents (subagents) still working, including background ones after the reply is done.
  $helpers = 0
  if ($s.steps) { $helpers = @($s.steps.PSObject.Properties | Where-Object { $_.Value.agent }).Count }
  if ($helpers -gt 0 -and $s.waiting) {
    $word = if ($helpers -eq 1) { '1 helper agent' } else { "$helpers helper agents" }
    $card.TurnText.Text += Join-Phrases "  ·  reply done, waiting for $word"
  }
  Draw-Team $card $s $now $true
  Draw-Activity $card @($tl.rows | Where-Object { -not $_.agent }) $maxRows   # helpers are shown in the Team view

  # Notice: grows open while it applies, then folds away. "Needs you" comes first, then a step that
  # just failed (shown for 45 seconds, with what failed), then the usual re-estimate notice.
  $lastFail = $null
  $own = @((Get-List $s.log) | Where-Object { -not $_.agent } | Sort-Object { [double]$_.endedAt })
  if ($own.Count -gt 0 -and $own[-1].ok -eq $false -and ($now - [double]$own[-1].endedAt) -lt 45000) { $lastFail = $own[-1] }
  $card.nyText = $null
  # Back to the usual look first (each refresh decides again).
  $card.root.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'CardBorder'); $card.root.BorderThickness = 1
  $card.Notice.BorderThickness = 0
  if ($nySince) {
    # Seen from across the room: an amber edge on the card, a bar on the notice, and the step and
    # clock saying "paused". (Kept still: no pulsing.)
    $card.Dot.Fill = $script:T.wait
    $card.root.BorderBrush = $script:T.wait; $card.root.BorderThickness = 1.5
    $msg = (([string]$s.needsYou.message) -replace '^\s*Claude needs your permission\s*', '') -replace '^\s*Claude ', ''
    $card.NoticeText.Inlines.Clear()
    $b = New-Object System.Windows.Documents.Run('Needs your OK'); $b.FontWeight = 'SemiBold'
    [void]$card.NoticeText.Inlines.Add($b)
    $rest = $(if ($msg -match '^to ') { " $msg" } elseif ($msg) { "  ·  $msg" } else { '' }) + ('  ·  waiting {0}' -f (Format-Ms $waitNow))
    [void]$card.NoticeText.Inlines.Add((New-Object System.Windows.Documents.Run((Format-NoWidow $rest))))
    $card.Notice.Background = $script:T.waitBg; $card.NoticeText.Foreground = $script:T.wait
    $card.Notice.BorderBrush = $script:T.wait; $card.Notice.BorderThickness = '3,0,0,0'
    Set-Shown $card.Notice $true $now
    if ($card.StepPanel.Visibility -eq 'Visible') { $card.StepHead.Text = 'THIS STEP  ·  PAUSED' }
    $card.NowLabel.Foreground = $script:T.sub   # the step isn't running while it waits for you
    $card.Clock.Text = (Format-Ms $spent) + '  ·  paused'; $card.Clock.Foreground = $script:T.muted
    $card.nyText = 'Needs your OK  ·  {0}' -f ((Format-Ms $waitNow) -replace ' 00s$', '')
  } elseif ($lastFail) {
    $what = if ($lastFail.detail) { "$($lastFail.label)  ·  $($lastFail.detail)" } else { [string]$lastFail.label }
    $card.NoticeText.Text = Format-NoWidow ('✗ Failed: {0}' -f $what)
    $card.Notice.Background = $script:T.failBg; $card.NoticeText.Foreground = $script:T.failText
    Set-Shown $card.Notice $true $now
  } elseif ($card.noticeInfo -and $now -lt $card.noticeInfo.until) {
    $card.Notice.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'NoticeBg')
    $card.NoticeText.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'NoticeText')
    $card.NoticeText.Text = $card.noticeInfo.text
    Set-Shown $card.Notice $true $now
  } else {
    Set-Shown $card.Notice $false $now
  }
  if ($prefs.progressOnly) { Set-ProgressRow $card $spent $now }

  if (-not $card.wasBusy) { $card.busySince = $now }
  $card.wasBusy = $true
}

# The slim row's right-hand text: lighter than the chat name, and never more than 60% of the row,
# so the name always keeps room (it is cut with an ellipsis instead).
function Set-RowTextStyle($card) {
  $card.Clock.FontWeight = 'Normal'
  $card.Clock.TextTrimming = 'CharacterEllipsis'
  # A new card has no width yet on its first refresh: use the list's width instead.
  $w = $card.root.ActualWidth; if ($w -le 0) { $w = $ui.Sessions.ActualWidth }
  if ($w -gt 0) { $card.Clock.MaxWidth = [math]::Max(120, $w * 0.6) }
}

# "Show only progress": a working card as one slim row: the chat name, then what it is doing,
# the percentage and the time left, with the live coloured timeline as a thin line underneath.
# The card is filled in as usual first (so the numbers are current), then folded or kept folded.
function Set-ProgressRow($card, [double]$spent, [double]$now) {
  if (-not $card.compact) { Enter-Compact $card $now }
  elseif ($card.settleAt -and $now -ge $card.settleAt) { Complete-Compact $card }
  if (-not $card.settleAt) {
    # Filling the card in may have shown a part again (a new step, a notice): keep them folded.
    foreach ($p in (Get-FoldParts $card)) { if ($p.Visibility -ne 'Collapsed') { $p.BeginAnimation($P_Height, $null); $p.Visibility = 'Collapsed' } }
  }
  $step = ($card.NowLabel.Text -replace '\s+\(\+\d+ more in parallel\)$', '')
  # Short times in the slim row ("~1m" not "~1m 00s"), so the chat name keeps as much room as it can.
  $left = (Format-Ms $card.jobLeft) -replace ' 00s$', ''
  $nums = if ($null -ne $card.jobPct) { '{0}%  ·  ~{1} left' -f [math]::Floor($card.jobPct), $left } else { '{0}  ·  learning' -f ((Format-Ms $spent) -replace ' 00s$', '') }
  $card.Clock.Text = if ($card.nyText) { $card.nyText } elseif ($step) { "$step  ·  $nums" } else { $nums }
  if ($card.nyText) { $card.Clock.Foreground = $script:T.wait }
  Set-RowTextStyle $card
}

# Fills one card for a chat that finished in the last two minutes.
function Update-FinishedCard($card, $s, [double]$now, [int]$maxRows, [bool]$others = $false) {
  [void](Update-BgPanel $card $s $now)
  # The chime, unless a notification (with its own sound) says it: see Update-Notices.
  if ($card.wasBusy -and $prefs.sound -and ($now - $card.busySince) -gt 30000 -and -not ($prefs.notify -and -not $Demo -and (Get-JobNotice '' $s))) { [System.Media.SystemSounds]::Asterisk.Play() }
  $card.wasBusy = $false
  $card.waitNow = 0
  $t0 = [double]$s.lastTurnStartedAt; $t1 = [double]$s.finishedAt
  $took = [math]::Max(0.0, $t1 - $t0 - [math]::Max(0.0, [double](Get-Finite $s.pausedMs)))
  # A finished job doesn't change: its timeline and summary are worked out once (per look), and the
  # drawing below is skipped on later refreshes, so they don't steal frames from the fold.
  $logN = (Get-List $s.log).Count
  $fk = '{0}|{1}|{2}|{3}|{4}|{5}|{6}|{7}' -f $t0, $t1, $logN, $maxRows, $script:T.GetHashCode(), $prefs.details, $prefs.progressOnly, [int]$card.Seg.ActualWidth
  $fresh = $card.finKey -ne $fk
  if ($fresh) {
    $card.finKey = $fk
    $card.finTl = Get-Timeline $s $t0 $t1 $now $false
    $card.finFails = @((Get-List $s.log) | Where-Object { $_.ok -eq $false }).Count
    # How it ended: on an error, on a failed step of Claude's own, or done (same rule as the notes).
    $lastOwn = @((Get-List $s.log) | Where-Object { -not $_.agent -and -not $_.by } | Sort-Object { [double](Get-Finite $_.endedAt) }) | Select-Object -Last 1
    $card.finEnd = 'Done'
    if ($s.endedOn -and $s.endedOn -isnot [string] -and [double](Get-Finite $s.endedOn.at) -ge $t0) { $card.finEnd = 'Stopped' }
    elseif ($lastOwn -and $lastOwn.ok -eq $false) { $card.finEnd = 'Failed' }
  }
  $tl = $card.finTl; $fails = $card.finFails; $endWord = $card.finEnd
  $endBrush = switch ($endWord) { 'Stopped' { $script:T.wait } 'Failed' { $script:T.fail } default { $script:T.done } }
  # Claude's reply is done but something it started still runs: not "Finished" yet.
  $stillBg = [int]$card.bgRunning -gt 0 -and $endWord -eq 'Done'
  if ($stillBg) { $endBrush = Get-CatBrush ([string]$card.bgTop.t.cat) }
  $card.Chat.Text = Get-ChatName $s
  $card.Dot.Fill = $endBrush
  # Minimise to a one-line "done" row when other cards are on screen (after a short hold, and only
  # if there is time left to see it). A card on its own keeps its full summary.
  # The hold counts from when this card first SHOWED "Finished" (in Saver mode that can be a refresh
  # or two after the chat actually finished), so the summary is always seen before it minimises.
  $age = $now - $t1
  if (-not $card.finSeen) { $card.finSeen = $now }
  if ($card.compact) { if ($card.settleAt -and $now -ge $card.settleAt) { Complete-Compact $card } }
  # (Not while something it started still runs in the background: that progress is what you'd want to see.)
  elseif ($prefs.progressOnly -or ($others -and -not $stillBg -and ($now - $card.finSeen) -ge $HOLD_MS -and ($DONE_MS - $age) -gt 2000)) { Enter-Compact $card $now }
  if ($card.compact) {
    $card.Clock.Foreground = $script:T.sub   # the summary sits quieter than the chat name
    Set-RowTextStyle $card
    $card.Clock.Text = '{3}  ·  {0}  ·  {1} steps{2}' -f (Format-Ms $took), $logN, $(if ($fails) { "  ·  $fails failed" } else { '' }), $endWord
    if ($stillBg) {   # a one-line row: what runs in the background, and how far
      $bi = $card.bgTop.info
      $card.Clock.Text = '{0}  ·  {1}' -f ([string]$card.bgTop.t.label), $(if ($null -ne $bi.pct) { '{0:0}%' -f [math]::Floor($bi.pct) } else { 'running' })
    }
    if ($fresh -or $card.finDrawn -ne 'row') { Draw-Segments $card $tl.segs $t0 ([math]::Max($t1 - $t0, 1000)); $card.finDrawn = 'row' }
    return
  }
  $card.Clock.Text = if ($stillBg) { 'Replied' } else { $endWord }
  $card.NowPanel.Visibility = 'Visible'
  $card.NowLabel.Text = if ($stillBg) { 'Reply done' } elseif ($endWord -eq 'Done') { 'Finished' } else { $endWord }
  if ($stillBg) { $card.NowLabel.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMain') } else { $card.NowLabel.Foreground = $endBrush }
  Set-Shown $card.NowDetail $false $now
  Set-Shown $card.StepPanel $false $now
  Set-Shown $card.Notice $false $now
  $card.TurnPct.Text = '100%'
  $card.TurnText.Text = Join-Phrases ('Took {0}  ·  {1} steps{2}' -f (Format-Ms $took), $logN, $(if ($fails) { "  ·  $fails failed" } else { '' }))
  if ($fresh -or $card.finDrawn -ne 'full') {
    Draw-Segments $card $tl.segs $t0 ([math]::Max($t1 - $t0, 1000))
    Draw-Team $card $s $now $false
    Draw-Activity $card @($tl.rows | Where-Object { -not $_.agent }) $maxRows   # helpers are shown in the Team view
    $card.finDrawn = 'full'
  }
}

# ---------- commands running in the background (a render, a build) ----------
# hook.js records a command Claude started in the background, with the file its output streams into.
# Here that file's last lines say how far it is (what it prints: "frame 120/300", "45%") and whether
# it has finished (Claude Code ends the file with "[exited with code N]").
$BG_SHOW_DONE_MS = 90000      # a finished one stays this long (done, or failed with its code)
$BG_QUIET_MS = 600000         # running but printing nothing for this long: no longer shown
$script:bgCache = @{}         # output file -> @{ stamp; info }
$script:bgNoted = @{}         # task id -> noted its end
function Get-BgInfo($t) {
  $path = [string]$t.out
  if (-not $path -or $path -notmatch '[\\/]tasks[\\/][\w.-]+\.output$' -or $path -match '^[\\/]{2}') { return $null }
  # Only Claude Code's own task files (temp folder or ~\.claude), never a network path.
  try { $full = [IO.Path]::GetFullPath($path) } catch { return $null }
  if (-not (@([IO.Path]::GetTempPath(), (Join-Path $env:USERPROFILE '.claude\')) | Where-Object { $full.StartsWith([IO.Path]::GetFullPath($_), [StringComparison]::OrdinalIgnoreCase) })) { return $null }
  try {
    $fi = New-Object System.IO.FileInfo($path)
    if (-not $fi.Exists) { return $null }
    $stamp = '{0}|{1}' -f $fi.Length, $fi.LastWriteTimeUtc.Ticks
    $c = $script:bgCache[$path]
    if ($c -and $c.stamp -eq $stamp) { return $c.info }
    $fs = [System.IO.File]::Open($path, 'Open', 'Read', [System.IO.FileShare]'ReadWrite, Delete')
    try {
      $n = [int][math]::Min(8192, $fs.Length); [void]$fs.Seek(-$n, 'End')
      $buf = New-Object byte[] $n; [void]$fs.Read($buf, 0, $n)
    } finally { $fs.Dispose() }
    # (Some PowerShell output is UTF-16: zero bytes between the letters.)
    $bom16 = $n -ge 2 -and $buf[0] -eq 0xFF -and $buf[1] -eq 0xFE
    $enc = if ($bom16 -or ($n -ge 4 -and ($buf[1] -eq 0 -or $buf[2] -eq 0) -and ($buf -contains 0))) { [System.Text.Encoding]::Unicode } else { [System.Text.Encoding]::UTF8 }
    # Colour codes (ESC [ ... m) and window-title codes (ESC ] ... BEL) are not text.
    # Claude Code adds "[exited with code N]" itself, in UTF-8, even after UTF-16 output: read that end as UTF-8.
    $exit8 = $null
    if ($enc -eq [System.Text.Encoding]::Unicode) {
      $k = [math]::Min(64, $n); $tail8 = [System.Text.Encoding]::UTF8.GetString($buf, $n - $k, $k)
      $m8 = [regex]::Match($tail8, '[\r\n]*\[exited with code (-?\d+)\]\s*$')   # (with the UTF-8 line breaks before it)
      if ($m8.Success) { $exit8 = [long]$m8.Groups[1].Value; $cutN = $n - ($tail8.Length - $m8.Index); if ($cutN -lt 0) { $cutN = 0 }
        # The text ends right before the marker, so an odd length means it starts one byte in (the tail of a big file).
        $s0 = $cutN % 2; $buf = if ($cutN - $s0 -gt 0) { [byte[]]$buf[$s0..($cutN - 1)] } else { [byte[]]@() } }
    }
    $text = $enc.GetString([byte[]]$buf).Replace([string][char]0, '').TrimStart([char]0xFEFF) -replace '\x1b\][^\x07\x1b]*(\x07|\x1b\\)', '' -replace '\x1b\[[0-9;?]*[A-Za-z]', ''
    # A progress bar rewrites its line with carriage returns: keep what is after the last one.
    $lines = @($text -split "`n" | ForEach-Object { ($_.TrimEnd("`r") -split "`r")[-1].Trim() } | Where-Object { $_ })
    $info = @{ exit = $null; pct = $null; line = ''; at = [double]([DateTimeOffset]$fi.LastWriteTimeUtc).ToUnixTimeMilliseconds() }
    $m = [regex]::Match($text, '\[exited with code (-?\d+)\]\s*$')
    if ($null -ne $exit8) { $info.exit = $exit8 }
    if ($m.Success) { $info.exit = [long]$m.Groups[1].Value <# long: Windows crash codes like 3221225477 don't fit an int #>; $lines = @($lines | Where-Object { $_ -notmatch '^\[exited with code' }) }
    for ($i = $lines.Count - 1; $i -ge 0 -and $i -ge $lines.Count - 3; $i--) {   # (only the newest lines: an old "100%" from an earlier phase doesn't count)
      $l = $lines[$i]
      $p = [regex]::Match($l, '(?<![\d.])(\d{1,3}(?:\.\d+)?)\s*%')   # (not the "000%" of 1000%)
      $f = [regex]::Match($l, '(?<![\w/:.-])(\d+)\s*/\s*(\d+)(?![\w/:.%-])')   # a count like 120/300 (not a date, a time, a URL or 12/34ms)
      if ($p.Success -and [double]$p.Groups[1].Value -le 100) { $info.pct = [double]$p.Groups[1].Value; break }
      if ($f.Success -and [double]$f.Groups[2].Value -ge 10 -and [double]$f.Groups[1].Value -le [double]$f.Groups[2].Value) { $info.pct = 100 * [double]$f.Groups[1].Value / [double]$f.Groups[2].Value; break }
    }
    if ($lines.Count) { $info.line = $lines[-1]; if ($info.line.Length -gt 90) { $info.line = $info.line.Substring(0, 90) + '...' } }
    if ($script:bgCache.Count -gt 200) { $script:bgCache.Clear() }   # (files of commands long gone)
    $script:bgCache[$path] = @{ stamp = $stamp; info = $info }
    return $info
  } catch { return $null }
}
# The background commands of a chat worth showing now: running, or finished a moment ago.
function Get-BgShown($s, [double]$now) {
  if (-not $s.bg -or $s.bg -is [string]) { return @() }
  $out = @()
  foreach ($p in $s.bg.PSObject.Properties) {
    $t = $p.Value; $info = Get-BgInfo $t
    if (-not $info) { continue }
    $running = $null -eq $info.exit
    # Running but quiet for a while (a dev server, a watcher): not shown, so it doesn't hold the card up for hours.
    if ($running -and ($now - $info.at) -gt $BG_QUIET_MS) { continue }
    if (-not $running) { Send-BgNote $p.Name $s $t $info }   # (at once, when its end is first seen)
    if (-not $running -and ($now - $info.at) -gt $BG_SHOW_DONE_MS) { continue }
    $out += [pscustomobject]@{ id = $p.Name; t = $t; info = $info; running = $running }
  }
  return @($out | Sort-Object { -not $_.running }, { [double]$_.t.startedAt })   # running ones first
}
# A background command that ran a while and has now ended leaves a note (like a long job does).
function Send-BgNote($id, $s, $t, $info) {
  if ($script:bgNoted.ContainsKey($id)) { return }
  $script:bgNoted[$id] = $true
  if (-not $prefs.notify -or $Demo -or $Snapshot -or $SelfTest) { return }
  $took = [double]$info.at - [double](Get-Finite $t.startedAt)
  if ($took -lt $NOTE_BAD_MS -or [double]$info.at -lt $script:noteFrom) { return }
  $folder = (Get-ChatName $s) -replace '\s+·.*$', ''
  $ok = $info.exit -eq 0
  $n = @{ id = "bg-$id"; folder = $folder; kind = $(if ($ok) { 'done' } else { 'failed' }) }
  $n.line1 = $(if ($ok) { "Finished in the background  ·  $folder" } else { "Failed in the background  ·  $folder" })
  $n.line2 = '{0}  ·  {1}{2}' -f ([string]$t.label), (Format-Ms $took), $(if ($ok) { '' } else { "  ·  exit code $($info.exit)" })
  $n.mini = $(if ($ok) { "Done  ·  $([string]$t.label)" } else { "Failed  ·  $([string]$t.label)" })
  try { Add-Notice $n ([double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) } catch {}
}
# Draws a card's background rows (made once per command, then updated in place). Returns how many run.
function Update-BgPanel($card, $s, [double]$now) {
  $shown = @(Get-BgShown $s $now)
  if (-not $card.bgRows) { $card.bgRows = @{} }
  $ids = @($shown | ForEach-Object { $_.id })
  foreach ($k in @($card.bgRows.Keys)) { if ($ids -notcontains $k) { $card.Bg.Children.Remove($card.bgRows[$k].root); $card.bgRows.Remove($k) } }
  Set-Shown $card.BgPanel ([bool]$shown.Count) $now   # (grows and folds smoothly; stays folded in a one-line row)
  if (-not $shown.Count) { $card.bgRunning = 0; $card.bgTop = $null; return 0 }
  $run = 0
  foreach ($b in $shown) {
    $r = $card.bgRows[$b.id]
    if (-not $r) {
      $root = New-Object System.Windows.Controls.StackPanel; $root.Margin = '0,0,0,7'
      $head = New-Object System.Windows.Controls.DockPanel
      $right = New-Object System.Windows.Controls.TextBlock; $right.FontFamily = 'Segoe UI'; $right.FontSize = 11; $right.Margin = '8,0,0,0'
      $right.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextSub'); [System.Windows.Controls.DockPanel]::SetDock($right, 'Right')
      $name = New-Object System.Windows.Controls.TextBlock; $name.FontFamily = 'Segoe UI'; $name.FontSize = 12; $name.TextTrimming = 'CharacterEllipsis'
      $name.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMain')
      [void]$head.Children.Add($right); [void]$head.Children.Add($name)
      $track = New-Object System.Windows.Controls.Border; $track.Height = 5; $track.CornerRadius = 2.5; $track.Margin = '0,4,0,0'
      $track.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Track')
      $fill = New-Object System.Windows.Controls.Border; $fill.CornerRadius = 2.5; $fill.HorizontalAlignment = 'Left'; $fill.Width = 0; $track.Child = $fill
      $line = New-Object System.Windows.Controls.TextBlock; $line.FontFamily = 'Cascadia Mono, Consolas'; $line.FontSize = 10.5; $line.Margin = '0,3,0,0'; $line.TextTrimming = 'CharacterEllipsis'
      $line.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMuted')
      [void]$root.Children.Add($head); [void]$root.Children.Add($track); [void]$root.Children.Add($line)
      [void]$card.Bg.Children.Add($root)
      $r = @{ root = $root; name = $name; right = $right; track = $track; fill = $fill; line = $line; lastPct = -1; lastTw = 0 }
      $card.bgRows[$b.id] = $r
    }
    $info = $b.info; $t = $b.t
    $spent = $(if ($b.running) { $now } else { [double]$info.at }) - [double](Get-Finite $t.startedAt)
    $color = if (-not $b.running) { if ($info.exit -eq 0) { $script:T.done } else { $script:T.fail } } else { Get-CatBrush ([string]$t.cat) }
    if (-not $color) { $color = $script:T.accent }
    $r.fill.Background = $color
    $r.name.Text = [string]$t.label
    if ($b.running) {
      $run++
      $r.right.Text = '{0}  ·  {1}' -f $(if ($null -ne $info.pct) { '{0:0}%' -f [math]::Floor($info.pct) } else { 'running' }), (Format-Ms $spent)
      $r.line.Text = if ($info.line) { $info.line } else { 'Waiting for output…' }
    } else {
      $r.right.Text = if ($info.exit -eq 0) { 'done  ·  {0}' -f (Format-Ms $spent) } else { 'failed (code {0})  ·  {1}' -f $info.exit, (Format-Ms $spent) }
      $r.line.Text = $info.line
    }
    # The bar: its printed progress; while it prints none, a still, dimmed stub (it doesn't pretend to know).
    # (Sized against the bar's real width: while the card is hidden, e.g. in the slim bar, wait.)
    $tw = [double]$r.track.ActualWidth
    $pct = if (-not $b.running) { 100 } elseif ($null -ne $info.pct) { $info.pct } else { 15 }
    $r.fill.Opacity = if ($b.running -and $null -eq $info.pct) { 0.4 } else { 1 }
    if ($tw -gt 0 -and ([math]::Abs($pct - $r.lastPct) -ge 0.2 -or [math]::Abs($tw - [double]$r.lastTw) -ge 1)) { $r.lastPct = $pct; $r.lastTw = $tw; Move-ToOnce $r.fill $P_Width ($tw * $pct / 100) 400 }
  }
  $card.bgRunning = $run
  $card.bgTop = @($shown | Where-Object { $_.running }) | Select-Object -First 1
  return $run
}

# ---------- notes in the window: a long job finished, failed, or stopped on an error ----------
# A finished card folds away after a few seconds, so a job that ended while you were away leaves a
# note under the header that stays until you dismiss it (finished-OK notes go after an hour).
# Decided from state.json on every refresh (also while the window is hidden), once per job.
$NOTE_LONG_MS = 120000   # a job this long is one you probably walked away from
$NOTE_BAD_MS = 30000     # a failed step or an error: worth a note sooner
$NOTE_GROUP_MS = 10000   # jobs that end this close together share one note
$NOTE_KEEP_MS = 3600000  # a finished-OK note clears itself after an hour (problems stay until dismissed)
$NOTE_SHOW = 3           # notes shown at once; the rest are counted on a "+N more" row
$script:noted = @{}      # chat|job start -> when it was handled, so each job notes once
$script:notices = New-Object System.Collections.ArrayList   # newest first
$script:noteN = 0
$script:noteHeld = @{}   # chat -> its note, waiting for its card to leave
$script:noteShowAll = $false   # "Show N more" was clicked
$script:noteUndo = $null      # just cleared: @{ items; until } for the Undo link
$script:noteFrom = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()   # never for jobs that ended before the app started
$ERROR_NAMES = @{ rate_limit = @('Rate limit reached', 'Rate limit'); authentication_failed = @('Signed out of Claude', 'Signed out')
  oauth_org_not_allowed = @('Not allowed by your organization', 'Not allowed'); account_on_hold = @('Account on hold', 'Account on hold')
  billing_error = @('A billing problem', 'Billing'); invalid_request = @('The request was refused', 'Refused'); model_not_found = @('Model not available', 'No model')
  server_error = @('Claude''s servers had a problem', 'Server error'); max_output_tokens = @('The reply got too long', 'Reply too long'); cloud_credential_error = @('Cloud sign-in failed', 'Sign-in') }

# What a finished job's note says, or $null when it isn't worth one.
function Get-JobNotice($id, $s) {
  # (Get-Finite turns a missing value into 0, so check that they are there first.)
  if ($null -eq $s.lastTurnStartedAt -or $null -eq $s.finishedAt) { return $null }
  $t0 = Get-Finite $s.lastTurnStartedAt; $t1 = Get-Finite $s.finishedAt
  if (-not $t0 -or -not $t1) { return $null }
  $took = if ($null -ne $s.lastTurnMs) { Get-Finite $s.lastTurnMs } else { $null }   # working time, waits for your OK left out (hook.js)
  if ($null -eq $took -or $took -lt 0) { $took = [math]::Max(0.0, $t1 - $t0 - [math]::Max(0.0, [double](Get-Finite $s.pausedMs))) }
  $log = @(Get-List $s.log)
  $fails = @($log | Where-Object { $_.ok -eq $false }).Count
  # Claude's own last step (a helper's failure that Claude went past doesn't count).
  $last = @($log | Where-Object { -not $_.agent -and -not $_.by } | Sort-Object { [double](Get-Finite $_.endedAt) }) | Select-Object -Last 1
  $folder = (Get-ChatName $s) -replace '\s+·.*$', ''
  $n = @{ id = $id; folder = $folder; kind = 'done' }
  $err = if ($s.endedOn -and $s.endedOn -isnot [string] -and [double](Get-Finite $s.endedOn.at) -ge $t0) { [string]$s.endedOn.error } else { $null }
  if ($err) {
    if ($took -lt $NOTE_BAD_MS) { return $null }
    $what = if ($ERROR_NAMES.ContainsKey($err)) { $ERROR_NAMES[$err] } else { @('Claude hit an error', 'Error') }
    $n.kind = 'error'; $n.line1 = "Stopped  ·  $folder"; $n.line2 = '{0}  ·  after {1}' -f $what[0], (Format-Ms $took)
    $n.mini = "Stopped  ·  $folder  ·  $($what[1])"
  } elseif ($last -and $last.ok -eq $false) {
    if ($took -lt $NOTE_BAD_MS) { return $null }
    $n.kind = 'failed'; $n.line1 = "Failed  ·  $folder"; $n.line2 = 'Last step failed: {0}  ·  {1}' -f ([string]$last.label), (Format-Ms $took)
    $n.mini = "Failed  ·  $folder"
  } else {
    if ($took -lt $NOTE_LONG_MS) { return $null }
    $n.line1 = "Done  ·  $folder"
    $n.line2 = 'Took {0}  ·  {1} steps{2}' -f (Format-Ms $took), $log.Count, $(if ($fails -gt 1) { "  ·  $fails steps failed" } elseif ($fails) { '  ·  1 step failed' } else { '' })
    $n.mini = "Done  ·  $folder  ·  $(Format-Ms $took)"
  }
  return $n
}

# The × on each note (same hover as the gear).
$noteCloseXaml = @'
<Button xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml" Width="20" Height="20" VerticalAlignment="Top" Cursor="Hand" ToolTip="Dismiss" Focusable="False">
  <Button.Template>
    <ControlTemplate TargetType="Button">
      <Grid Background="Transparent">
        <Border x:Name="Hover" CornerRadius="5" Background="{DynamicResource Track}" Opacity="0"/>
        <TextBlock x:Name="Glyph" Text="&#xE711;" FontFamily="Segoe MDL2 Assets" FontSize="9" Foreground="{DynamicResource TextMuted}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
      </Grid>
      <ControlTemplate.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter TargetName="Glyph" Property="Foreground" Value="{DynamicResource TextMain}"/>
          <Setter TargetName="Hover" Property="Opacity" Value="1"/>
        </Trigger>
      </ControlTemplate.Triggers>
    </ControlTemplate>
  </Button.Template>
</Button>
'@

function New-NoticeEl($n) {
  $b = New-Object System.Windows.Controls.Border
  $b.CornerRadius = 6; $b.Padding = '10,6,4,6'; $b.Margin = '0,0,0,6'; $b.BorderThickness = '3,0,0,0'
  $b.Cursor = 'Hand'; $b.ToolTip = 'Click to dismiss'; $b.Tag = $n.key; $b.ClipToBounds = $true
  $g = New-Object System.Windows.Controls.Grid
  foreach ($w in 'Auto', '*', 'Auto') { $c = New-Object System.Windows.Controls.ColumnDefinition; $c.Width = $w; [void]$g.ColumnDefinitions.Add($c) }
  $icon = New-Object System.Windows.Controls.TextBlock
  $icon.FontFamily = 'Segoe MDL2 Assets'; $icon.FontSize = 11; $icon.Margin = '0,3,8,0'; $icon.VerticalAlignment = 'Top'
  $sp = New-Object System.Windows.Controls.StackPanel; [System.Windows.Controls.Grid]::SetColumn($sp, 1)
  $l1 = New-Object System.Windows.Controls.TextBlock; $l1.FontFamily = 'Segoe UI'; $l1.FontSize = 12; $l1.FontWeight = 'SemiBold'; $l1.TextTrimming = 'CharacterEllipsis'
  $l1.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextMain')
  $l2 = New-Object System.Windows.Controls.TextBlock; $l2.FontFamily = 'Segoe UI'; $l2.FontSize = 11; $l2.Margin = '0,1,0,0'; $l2.TextTrimming = 'CharacterEllipsis'
  [void]$sp.Children.Add($l1); [void]$sp.Children.Add($l2)
  # (The ×'s look is parsed once and shared: parsing XAML for every note cost ~50 ms on the UI thread.)
  if (-not $script:noteCloseTpl) { $script:noteCloseTpl = ([Windows.Markup.XamlReader]::Parse($noteCloseXaml)).Template }
  $x = New-Object System.Windows.Controls.Button
  $x.Template = $script:noteCloseTpl; $x.Width = 20; $x.Height = 20; $x.VerticalAlignment = 'Top'; $x.Cursor = 'Hand'; $x.ToolTip = 'Dismiss'; $x.Focusable = $false
  [System.Windows.Controls.Grid]::SetColumn($x, 2); $x.Margin = '4,0,0,0'; $x.Tag = $n.key
  [System.Windows.Automation.AutomationProperties]::SetName($x, 'Dismiss')
  $x.Add_Click({ param($sender, $ev) try { Remove-Notice ([string]$sender.Tag) } catch { Write-UiError $_ } })
  $b.Add_MouseLeftButtonUp({ param($sender, $ev) try { Remove-Notice ([string]$sender.Tag) } catch { Write-UiError $_ } })
  [void]$g.Children.Add($icon); [void]$g.Children.Add($sp); [void]$g.Children.Add($x)
  $b.Child = $g
  $n.el = $b; $n.icon = $icon; $n.l1 = $l1; $n.l2 = $l2
}

# A group note lists its chats; with one chat left it reads as that chat's own note.
function Set-GroupText($n) {
  $m = @($n.members)
  if ($m.Count -eq 1) { foreach ($k in 'kind', 'line1', 'line2', 'mini') { $n[$k] = $m[0][$k] }; return }
  $bad = @($m | Where-Object { $_.kind -ne 'done' }).Count
  $n.kind = if ($bad) { 'failed' } else { 'done' }
  $n.line1 = "$($m.Count) jobs finished"; $n.mini = $n.line1 + $(if ($bad) { "  ·  $bad failed" } else { '' })
  $n.line2 = '{0}  ·  {1}' -f ((@($m | ForEach-Object { $_.folder } | Select-Object -Unique)) -join ', '), $(if ($bad) { "$bad failed" } else { 'No problems' })
}

function Add-Notice($n, [double]$now, [bool]$quiet = $false) {
  # A newer note for the same chat replaces the older one.
  foreach ($o in @($script:notices)) { if (@($o.members).Count -eq 1 -and $o.members[0].id -eq $n.id) { Remove-Notice $o.key $true } }
  $newest = if ($script:notices.Count) { $script:notices[0] } else { $null }
  if ($newest -and ($now - $newest.at) -lt $NOTE_GROUP_MS -and -not (@($newest.members | ForEach-Object { $_.id }) -contains $n.id)) {
    $newest.members = @($newest.members) + $n; Set-GroupText $newest   # ended together: one note (and one chime)
    Update-NoticeLook $now   # (shows the group's new text now, not at the next refresh)
    return
  }
  $g = @{ key = 'n' + (++$script:noteN); at = $now; members = @($n) }
  Set-GroupText $g
  New-NoticeEl $g
  [void]$script:notices.Insert(0, $g)
  [void]$ui.Notices.Children.Insert(0, $g.el)
  Update-NoticeLook $now   # styled before it is measured (one line in "Show only progress")
  if ($script:perf.anim -and -not $Snapshot -and -not $script:reduce -and $window.IsVisible -and -not $prefs.mini) {
    # (Started after this refresh, on a fresh frame: see Start-Anim.)
    $g.el.Opacity = 0; Move-To $g.el $P_Opacity 1 220
    Set-HeightAnim $g.el 0 (Get-NaturalHeight $g.el) 220 $true
  }
  if ($prefs.sound -and -not $quiet) { try { [System.Media.SystemSounds]::Asterisk.Play() } catch {} }
}

function Remove-Notice([string]$key, [bool]$instant = $false) {
  $n = @($script:notices | Where-Object { $_.key -eq $key }) | Select-Object -First 1
  if (-not $n) { return }
  $script:notices.Remove($n)
  $el = $n.el
  if ($instant -or -not $script:perf.anim -or $script:reduce -or -not $el.IsVisible) { $ui.Notices.Children.Remove($el) }
  else {
    $el.IsHitTestVisible = $false
    Move-To $el $P_Opacity 0 200
    Set-HeightAnim $el $el.ActualHeight 0 200 $false
    $t = New-Object System.Windows.Threading.DispatcherTimer; $t.Interval = [TimeSpan]::FromMilliseconds(210); $t.Tag = $el
    $t.Add_Tick({ param($sender, $ev) $sender.Stop(); try { $ui.Notices.Children.Remove($sender.Tag); Update-NoticeLook ([double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) } catch {} })
    $t.Start()
  }
  if (-not $instant) { try { Update-NoticeLook ([double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()) } catch {} }
}

# Clear all, with a few seconds to take it back (it removes failures too).
function Clear-Notices {
  $now = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $items = @($script:notices)
  foreach ($n in $items) { Remove-Notice $n.key $true }
  $script:noteUndo = @{ items = $items; until = $now + 5000 }
  $script:noteShowAll = $false
  Update-NoticeLook $now
}
function Undo-ClearNotices {
  $u = $script:noteUndo; $script:noteUndo = $null
  if (-not $u) { return }
  foreach ($n in @($u.items)) {
    if ($n.el.Parent) { continue }
    [void]$script:notices.Add($n); [void]$ui.Notices.Children.Add($n.el)
    $n.el.BeginAnimation($P_Opacity, $null); $n.el.BeginAnimation($P_Height, $null); $n.el.Opacity = 1; $n.el.IsHitTestVisible = $true
  }
  Update-NoticeLook ([double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())
}
# A softer amber for "stopped" notes, so a failure (red) stays the loudest note.
function Get-NoteAmber {
  $c = $script:T.wait.Color
  if (-not $script:noteAmber -or $script:noteAmberFor -ne $c) {
    $script:noteAmber = New-Object System.Windows.Media.SolidColorBrush([System.Windows.Media.Color]::FromArgb(0x2E, $c.R, $c.G, $c.B)); $script:noteAmber.Freeze()
    $script:noteAmberFor = $c
  }
  return $script:noteAmber
}

# Colours (they follow the theme), the one-line form in "Show only progress", and the row under the notes.
function Update-NoticeLook([double]$now) {
  if ($script:noteUndo -and $now -ge $script:noteUndo.until) { $script:noteUndo = $null }
  foreach ($n in @($script:notices)) {
    if ($n.kind -eq 'done' -and ($now - $n.at) -gt $NOTE_KEEP_MS) { Remove-Notice $n.key $true }
  }
  $i = 0
  foreach ($n in @($script:notices)) {
    $bar = switch ($n.kind) { 'failed' { $script:T.fail } 'error' { $script:T.wait } default { $script:T.done } }
    switch ($n.kind) {
      'failed' { $n.el.Background = $script:T.failBg; $n.l2.Foreground = $script:T.failText }
      'error' { $n.el.Background = (Get-NoteAmber); $n.l2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextSub') }
      default { $n.el.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'CardBg'); $n.l2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'TextSub') }
    }
    $n.el.BorderBrush = $bar; $n.icon.Foreground = $bar
    $n.icon.Text = switch ($n.kind) { 'failed' { [string][char]0xE783 } 'error' { [string][char]0xE7BA } default { [string][char]0xE73E } }
    if ($prefs.progressOnly) { $n.l1.Text = $n.mini; $n.l2.Visibility = 'Collapsed'; $n.el.Padding = '10,3,4,3' }
    else { $n.l1.Text = $n.line1; $n.l2.Text = $n.line2; $n.l2.Visibility = 'Visible'; $n.el.Padding = '10,6,4,6' }
    [System.Windows.Automation.AutomationProperties]::SetName($n.el, ('{0}. {1}' -f $n.line1, $n.line2))
    $n.el.Visibility = if ($script:noteShowAll -or $i -lt $NOTE_SHOW) { 'Visible' } else { 'Collapsed' }
    $i++
  }
  # Under the notes: "Show N more · Clear all", or "Notes cleared · Undo" for 5 seconds after clearing.
  $more = $script:notices.Count - $NOTE_SHOW
  if ($more -le 0) { $script:noteShowAll = $false }
  if ($script:noteUndo) {
    $ui.NoticeShowMoreText.Text = 'Notes cleared'; $ui.NoticeShowMore.IsHitTestVisible = $false; $ui.NoticeShowMore.Cursor = $null
    $ui.NoticeClearText.Text = 'Undo'; $row = $true
  } else {
    $ui.NoticeShowMoreText.Text = if ($script:noteShowAll) { 'Show fewer' } else { "Show $more more" }
    $ui.NoticeShowMore.IsHitTestVisible = $true; $ui.NoticeShowMore.Cursor = 'Hand'
    $ui.NoticeClearText.Text = 'Clear all'; $row = $more -gt 0
  }
  $ui.NoticeMore.Visibility = if ($row) { 'Visible' } else { 'Collapsed' }
  # (Counted by what's on screen: a note folding away keeps the box open until it has gone.)
  $ui.NoticeBox.Visibility = if (($ui.Notices.Children.Count -gt 0 -or $script:noteUndo) -and -not $prefs.mini) { 'Visible' } else { 'Collapsed' }
}

# Called on every refresh with the state just read.
function Update-Notices($state, [double]$now) {
  if ($Demo -or $Snapshot -or $SelfTest) { return }
  if ($state -and $state.sessions) {
    foreach ($p in $state.sessions.PSObject.Properties) {
      try {
        $id = $p.Name; $s = $p.Value
        if ($s.turnStartedAt) {
          # That chat started a new job: its card shows it now, so its "finished" note goes.
          # (A failure or error note stays until you close it, as Settings says.)
          $script:noteHeld.Remove($id)
          foreach ($o in @($script:notices)) {
            $left = @($o.members | Where-Object { $_.id -ne $id -or $_.kind -ne 'done' })
            if ($left.Count -eq @($o.members).Count) { continue }
            if ($left.Count -eq 0) { Remove-Notice $o.key } else { $o.members = $left; Set-GroupText $o }
          }
          continue
        }
        if (-not $prefs.notify) { continue }
        if ($null -eq $s.finishedAt) { continue }
        $t1 = Get-Finite $s.finishedAt
        if (-not $t1 -or $t1 -lt $script:noteFrom -or ($now - $t1) -gt 60000) { continue }
        $k = "$id|$($s.lastTurnStartedAt)"
        if ($script:noted.ContainsKey($k)) { continue }
        $script:noted[$k] = $now
        $n = Get-JobNotice $id $s
        if ($n) {
          # Its card is still showing how it ended: the note waits and grows in as that card leaves,
          # so the window changes height once instead of twice. (The chime plays now.)
          if ($script:cards.ContainsKey($id) -and -not $script:cards[$id].leaving -and $window.IsVisible -and -not $prefs.mini) {
            $script:noteHeld[$id] = $n
            if ($prefs.sound) { try { [System.Media.SystemSounds]::Asterisk.Play() } catch {} }
          } else { Add-Notice $n $now }
        }
      } catch { Write-UiError $_ }
    }
  }
  foreach ($k in @($script:noted.Keys)) { if ($now - $script:noted[$k] -gt 86400000) { $script:noted.Remove($k) } }   # (hook.js forgets chats after a day too)
  # A held note whose card stays up only for background work (a long render): it doesn't wait for that.
  foreach ($hid in @($script:noteHeld.Keys)) {
    $hs = if ($state -and $state.sessions) { $state.sessions.$hid } else { $null }
    $hf = if ($hs) { Get-Finite $hs.finishedAt } else { $null }
    if (-not $hs -or ($hf -and ($now - $hf) -gt $DONE_MS + 1000)) { $hn = $script:noteHeld[$hid]; $script:noteHeld.Remove($hid); if ($prefs.notify) { try { Add-Notice $hn $now $true } catch {} } }
  }
  Update-NoticeLook $now
}

# ---------- demo ----------
if ($Demo) {
  $hook = Join-Path $PSScriptRoot 'hook.js'
  $demoJs = Join-Path $PSScriptRoot 'demo.js'
  $env:CLAUDE_PROGRESS_DIR = $dataDir
  Start-Process -FilePath 'node' -ArgumentList @("`"$demoJs`"", "`"$hook`"") -WindowStyle Hidden
}

# ---------- refresh loop ----------
# When opened by hand while Claude is idle, show for a few seconds even if "Hide when idle" is on,
# so it's clear the app started.
$script:startedAt = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
$GRACE = 6000
$DONE_MS = if ($Demo) { 120000 } else { 8000 }   # how long a finished chat's card stays (the demo keeps them to show the summary)
$script:cards = @{}
$script:seen = @{}; $script:seenN = 0   # the order cards first appeared in (see Update-View)
$script:order = ''
$MAX_CARDS = 10
$MAX_STATE_BYTES = 5MB
$script:lastGoodState = $null
# Install-timing check for testers: the installer writes when it started; the first live card
# after that adds when it appeared (install-timing.json, on this computer only).
# Only a Claude Code job (hooks, not a desktop chat) that started after the install counts, so
# leftover sessions or chats can't make the install look faster than it was.
$script:firstCardNoted = [bool]($Demo -or $Snapshot -or $SelfTest)
$script:installStartedAt = $null
function Set-FirstCard($active, [double]$now) {
  try {
    $f = Join-Path $script:root 'install-timing.json'   # $script: because Update-View has its own $root
    if ($null -eq $script:installStartedAt) {
      if (-not (Test-Path $f) -or (Get-Item $f).Length -gt 4KB) { $script:firstCardNoted = $true; return }
      $t = [IO.File]::ReadAllText($f) | ConvertFrom-Json
      if ($t.firstCardAt -or -not ($t.installerStartedAt -as [double])) { $script:firstCardNoted = $true; return }
      $script:installStartedAt = [double]$t.installerStartedAt
    }
    $fresh = @($active | Where-Object { -not ([string]$_.id).StartsWith('chat:') -and ($_.s.turnStartedAt -as [double]) -ge $script:installStartedAt })
    if ($fresh.Count -eq 0) { return }
    $script:firstCardNoted = $true
    $t = [IO.File]::ReadAllText($f) | ConvertFrom-Json
    if ($t.firstCardAt) { return }
    $t.firstCardAt = [int64]$now
    [IO.File]::WriteAllText($f, ($t | ConvertTo-Json -Compress))
  } catch { $script:firstCardNoted = $true }
}
$script:stateErrorLogged = $false
# Reads state.json without blocking hook.js from replacing it (share read, write and delete).
# If it can't be read or parsed, keep showing the last good state and log the reason once.
# The file's write time and length: when they haven't changed, the last parse is reused (checked
# again every 2 s anyway, in case two writes landed in one clock tick with the same length).
$script:stateStamp = ''; $script:stateParsedAt = 0.0
function Get-StateStamp { try { $fi = New-Object System.IO.FileInfo($stateFile); if ($fi.Exists) { return '{0}|{1}' -f $fi.LastWriteTimeUtc.Ticks, $fi.Length } } catch {}; return '' }
function Test-StateChanged { return (Get-StateStamp) -ne $script:stateStamp }
function Read-State {
  if (-not (Test-Path $stateFile)) { return $null }
  $stamp = Get-StateStamp; $tnow = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  if ($script:lastGoodState -and $stamp -eq $script:stateStamp -and ($tnow - $script:stateParsedAt) -lt 2000) { return $script:lastGoodState }
  $script:stateStamp = $stamp; $script:stateParsedAt = $tnow
  try {
    $fs = [System.IO.File]::Open($stateFile, 'Open', 'Read', [System.IO.FileShare]'ReadWrite, Delete')
    try {
      if ($fs.Length -gt $MAX_STATE_BYTES) { throw "state.json is too large ($($fs.Length) bytes)" }
      $text = (New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8)).ReadToEnd()
    } finally { $fs.Dispose() }
    $script:lastGoodState = $text | ConvertFrom-Json
    $script:stateErrorLogged = $false
  } catch {
    if (-not $script:stateErrorLogged) {
      $script:stateErrorLogged = $true
      # Short message only: some parse errors quote the whole file, which may hold prompt text.
      $msg = ($_.Exception.Message -replace '\s+', ' '); if ($msg.Length -gt 200) { $msg = $msg.Substring(0, 200) + '...' }
      try { Add-Content -Path (Join-Path $root 'window-errors.log') -Value "$(Get-Date -Format s) state.json: $msg" } catch {}
    }
  }
  return $script:lastGoodState
}

function Update-View {
  $now = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  Complete-Folds $now
  $state = Read-State
  try { Update-Notices $state $now } catch { Write-UiError $_ }
  $active = @(); $finished = @()
  if ($state -and $state.sessions) {
    foreach ($p in $state.sessions.PSObject.Properties) {
      # One damaged session is skipped; it never stops the others from showing.
      try {
        $s = $p.Value
        $upd = $s.updatedAt -as [double]; $fin = $s.finishedAt -as [double]
        # A chat silent for 30 minutes is treated as stopped.
        if (($s.turnStartedAt -as [double]) -and $upd -and ($now - $upd) -lt 1800000) { $active += [pscustomobject]@{ id = $p.Name; s = $s } }
        # A finished chat shows "Finished" for a few seconds, then its card folds away.
        # (It also stays while something it started in the background is still running, or just ended.)
        elseif ($fin -and ($s.lastTurnStartedAt -as [double]) -and (($now - $fin) -lt $DONE_MS -or @(Get-BgShown $s $now).Count -gt 0)) { $finished += [pscustomobject]@{ id = $p.Name; s = $s } }
      } catch {}
    }
  }
  $active = @($active | Sort-Object { $_.s.turnStartedAt -as [double] })
  if ($active.Count -gt 0 -and -not $script:firstCardNoted) { Set-FirstCard $active $now }
  $finished = @($finished | Sort-Object { $_.s.finishedAt -as [double] } -Descending)
  $shown = @(@($active) + @($finished) | Select-Object -First $MAX_CARDS)
  # Cards keep the place they first appeared in, so a chat that finishes (or starts again) minimises
  # or opens where it is instead of jumping to another position.
  foreach ($x in $shown) { if (-not $script:seen.ContainsKey($x.id)) { $script:seen[$x.id] = ++$script:seenN } }
  $shown = @($shown | Sort-Object { $script:seen[$_.id] })
  $maxRows = if ($shown.Count -gt 1) { 4 } else { 8 }

  # Create, update and order the cards. New cards fade in; cards that go away fade out first.
  $entering = @()
  foreach ($x in $shown) {
    if (-not $script:cards.ContainsKey($x.id)) { $script:cards[$x.id] = New-Card; $entering += $x.id }
    $card = $script:cards[$x.id]
    if ($card.leaving) { $card.leaving = $false; Stop-Leave $card }   # it came back while leaving
    $script:skipShown = [bool]$card.compact
    # (One chat's card failing to draw doesn't stop the others, or the rest of the refresh.)
    try { if ($x.s.turnStartedAt) { Update-ActiveCard $card $x.id $x.s $now $maxRows } else { Update-FinishedCard $card $x.s $now $maxRows ($shown.Count -gt 1) } } catch { Write-UiError $_ } finally { $script:skipShown = $false }
    Complete-Expand $card
  }
  $ids = @($shown | ForEach-Object { $_.id })
  foreach ($k in @($script:cards.Keys)) {
    if ($ids -contains $k) { continue }
    $card = $script:cards[$k]
    if (-not $card.leaving) {
      # Fade, shrink slightly and fold closed (with the gap above it), so the cards below glide up.
      $card.leaving = $true; $card.removeAt = $now + (Start-Leave $card)
      # Its note (held back while the card showed the result) grows in as the card folds away.
      if ($script:noteHeld.ContainsKey($k)) { $hn = $script:noteHeld[$k]; $script:noteHeld.Remove($k); if ($prefs.notify) { try { Add-Notice $hn $now $true } catch { Write-UiError $_ } } }
      # No animation (Saver mode): take it out now, not at the next refresh, so no empty gap lingers.
      if ($card.removeAt -le $now) { $script:cards.Remove($k); $script:seen.Remove($k) }
    } elseif ($now -ge $card.removeAt) {
      $script:cards.Remove($k); $script:seen.Remove($k)
    }
  }
  # Leaving cards keep their place until they have faded out.
  # Leaving cards keep their place too (not moved to the end), so they fade and fold where they are.
  $order = @($script:cards.Keys | Sort-Object { if ($script:seen.ContainsKey($_)) { $script:seen[$_] } else { [int]::MaxValue } })
  $orderKey = $order -join '|'
  if ($orderKey -ne $script:order) {
    $ui.Sessions.Children.Clear()
    foreach ($id in $order) { [void]$ui.Sessions.Children.Add($script:cards[$id].root) }
    $script:order = $orderKey
  }
  # Stagger: cards that appear together fade in 60ms apart; their space opens at once, so nothing jumps.
  $nth = 0
  foreach ($id in $entering) {
    $root = $script:cards[$id].root
    Show-Element $root 6 ($nth * 60)
    $nth++
    # Grow the new card open, so the window extends smoothly instead of jumping.
    if ($script:perf.anim -and -not $Snapshot -and -not $script:revealing) {   # (opening from the slim bar: the window grows instead)
      $root.ClipToBounds = $true
      $root.BeginAnimation($P_Height, $null)
      Set-HeightAnim $root 0 (Get-NaturalHeight $root) 280 $true
    }
  }

  # Header ("needs you" first: a chat waiting for your OK is the thing to see).
  $bgCards = @($script:cards.Values | Where-Object { -not $_.leaving -and $_.bgRunning -gt 0 })
  $bgN = 0; foreach ($bc in $bgCards) { $bgN += [int]$bc.bgRunning }
  $needIds = @($active | Where-Object { $null -ne (Get-WaitSince $_.s $now) -and $script:cards.ContainsKey($_.id) } | ForEach-Object { $_.id })
  $needN = $needIds.Count
  if ($needN -gt 0) {
    $ui.Dot.Fill = $script:T.wait
    $ui.Title.Text = if ($needN -gt 1) { "Claude needs you in $needN chats" } else { 'Claude needs you' }
  } elseif ($active.Count -gt 0) {
    $ui.Dot.Fill = $script:T.accent
    $ui.Title.Text = if ($active.Count -gt 1) { "Claude is working in $($active.Count) chats" } else { 'Claude is working' }
  } elseif ($bgN -gt 0) {
    # Claude's reply is done, but something it started is still running (a render, a build).
    $ui.Dot.Fill = $script:T.accent
    $ui.Title.Text = if ($bgN -gt 1) { "$bgN running in the background" } else { 'Running in the background' }
  } elseif ($finished.Count -gt 0) {
    $ui.Dot.Fill = $script:T.done
    $ui.Title.Text = 'Claude finished'
  } else {
    $ui.Dot.Fill = $script:T.done
    $ui.Title.Text = if ($Demo) { 'Demo finished - gear > Exit to close' }
      elseif ($prefs.hideIdle) { 'Claude is idle  ·  I''ll appear when Claude works' }
      else { 'Claude is idle' }
  }
  if ($prefs.mini) {
    # Minimized: header line + thin bar for the first working chat. (Right after minimizing, the chats
    # stay a moment longer while they fade out with the shrink: see Set-Mini.)
    if ($now -ge [double]$script:shrinkUntil) { $ui.Sessions.Visibility = 'Collapsed' }
    $ui.Legend.Visibility = 'Collapsed'
    # The bar just appeared: put its fill where the work is, instead of growing it from zero.
    $snapFill = $ui.MiniTrack.Visibility -ne 'Visible'
    $ui.Title.Text = if ($needN -gt 1) { "$needN need you" } elseif ($needN -gt 0) { 'Needs you' } elseif ($active.Count -gt 0) { 'Working' } elseif ($bgN -gt 0) { $bl = [string]$bgCards[0].bgTop.t.label; if ($bl.Length -gt 26) { $bl.Substring(0, 25) + '…' } elseif ($bl) { $bl } else { 'In the background' } } elseif ($finished.Count -gt 0) { 'Finished' } else { 'Idle' }
    # A note waiting for you: the bar says it (unless a chat needs your OK, which comes first).
    $note = if ($script:notices.Count -and $needN -eq 0) { $script:notices[0] } else { $null }
    $ui.NoticeX.Visibility = if ($note) { 'Visible' } else { 'Collapsed' }
    if ($note) {
      $ui.Title.Text = $note.mini
      # (While a chat works, the dot keeps showing that; the note is in the title.)
      if ($active.Count -eq 0) { $ui.Dot.Fill = switch ($note.kind) { 'failed' { $script:T.fail } 'error' { $script:T.wait } default { $script:T.done } } }
    }
    # The bar's final width (330 minus padding and border), not its width mid-shrink, so the fill
    # never overshoots while the window is still closing to the bar.
    $tw = [double]$ui.Shell.Width - 30; if ($tw -le 0) { $tw = 300 }
    $more = if ($active.Count -gt 1) { "$($active.Count) chats  ·  " } else { '' }
    $needC = @($needIds | ForEach-Object { $script:cards[$_] }) | Select-Object -First 1
    if ($needC) {
      # Claude waits for your OK: say how long, not a percentage that is standing still.
      $ui.MiniTrack.Visibility = 'Visible'
      # Short, so "Needs you" stays whole: which chat and how long (the longest wait when several).
      $longest = @($needIds | ForEach-Object { $script:cards[$_] } | Sort-Object { [double]$_.waitNow } -Descending) | Select-Object -First 1
      $ui.Count.Text = if ($needN -gt 1) { 'longest {0}' -f (Format-Ms $longest.waitNow) } else { '{0}  ·  {1}' -f ($needC.Chat.Text -replace '\s+·.*$', ''), (Format-Ms $needC.waitNow) }
      $ui.MiniFill.Background = $script:T.wait
      if ($null -ne $needC.jobPct) { if ($snapFill) { $ui.MiniFill.BeginAnimation($P_Width, $null); $ui.MiniFill.Width = $tw * $needC.jobPct / 100 } else { Move-ToOnce $ui.MiniFill $P_Width ($tw * $needC.jobPct / 100) 250 } }
    } elseif ($active.Count -gt 0) {
      $ui.MiniFill.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Accent')
      $c = $script:cards[$active[0].id]
      $ui.MiniTrack.Visibility = 'Visible'
      if ($null -ne $c.jobPct) {
        $ui.Count.Text = ('{0}{1}%  ·  ~{2} left' -f $more, [math]::Floor($c.jobPct), (Format-Ms $c.jobLeft))
        if ($snapFill) { $ui.MiniFill.BeginAnimation($P_Width, $null); $ui.MiniFill.Width = $tw * $c.jobPct / 100 }
        else { Move-To $ui.MiniFill $P_Width ($tw * $c.jobPctAhead / 100) $LEAD 'linear' }
      } else {
        $ui.Count.Text = ('{0}{1} elapsed  ·  learning' -f $more, (Format-Ms $c.jobSpent))
        Move-ToOnce $ui.MiniFill $P_Width ($tw * 0.15) 250
      }
    } elseif ($bgN -gt 0) {
      # Only background work running: the bar follows the first one's progress.
      $bg0 = $bgCards[0].bgTop
      $ui.MiniTrack.Visibility = 'Visible'
      $ui.MiniFill.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Accent')
      $bp = if ($bg0 -and $null -ne $bg0.info.pct) { [double]$bg0.info.pct } else { $null }
      # (Short, so the title stays whole: the percent, or the command's name when it prints none.)
      $ui.Count.Text = if ($null -ne $bp) { '{0:0}%' -f [math]::Floor($bp) } elseif ($bg0) { $lb = [string]$bg0.t.label; if ($lb.Length -gt 18) { $lb.Substring(0, 17) + '…' } else { $lb } } else { '' }
      Move-ToOnce $ui.MiniFill $P_Width ($tw * $(if ($null -ne $bp) { $bp } else { 15 }) / 100) 400
    } elseif ($note) {
      $ui.Count.Text = if ($script:notices.Count -gt 1) { '+{0}' -f ($script:notices.Count - 1) } else { '' }
      $ui.MiniTrack.Visibility = 'Collapsed'
    } elseif ($finished.Count -gt 0) {
      $ui.Count.Text = 'done'
      $ui.MiniTrack.Visibility = 'Visible'
      Move-ToOnce $ui.MiniFill $P_Width $tw 250
    } else {
      $ui.Count.Text = ''
      $ui.MiniTrack.Visibility = 'Collapsed'
    }
    # With a note in the title, the progress next to it stays short (just the percent), so the note fits.
    if ($note -and $active.Count -gt 0) { $c0 = $script:cards[$active[0].id]; $ui.Count.Text = '{0} working{1}' -f $active.Count, $(if ($c0 -and $null -ne $c0.jobPct) { '  ·  {0}%' -f [math]::Floor($c0.jobPct) } else { '' }) }
  } else {
    $ui.Sessions.Visibility = 'Visible'; $ui.MiniTrack.Visibility = 'Collapsed'; $ui.NoticeX.Visibility = 'Collapsed'
    # A done row that is still on its way out counts as done until it has gone.
    $doneN = $finished.Count + @($script:cards.Values | Where-Object { $_.leaving }).Count
    $needPart = if ($needN -gt 0) { "$needN needs you  ·  " } else { '' }
    $bgPart = if ($bgN -gt 0) { "  ·  $bgN in background" } else { '' }
    # A finished chat whose render still runs counts under "in background", not "done" (a working one was never in done).
    $doneN = [math]::Max(0, $doneN - @($finished | Where-Object { $fc = $script:cards[$_.id]; $fc -and -not $fc.leaving -and $fc.bgRunning -gt 0 }).Count)
    if ($bgN -gt 0) {
      # (Only what's there: zeros left out, so the title beside it stays whole.)
      $parts = @(); if ($needN -gt 0) { $parts += "$needN needs you" }; if ($active.Count -gt 0) { $parts += "$($active.Count) working" }; if ($doneN -gt 0) { $parts += "$doneN done" }; $parts += "$bgN in background"
      $ui.Count.Text = $parts -join '  ·  '
    } else {
      $ui.Count.Text = if ($shown.Count -gt 0 -or $doneN -gt 0) { "$needPart$($active.Count) working  ·  $doneN done" } else { '' }
    }
    $ui.Legend.Visibility = if ($shown.Count -gt 0 -and $prefs.details) { 'Visible' } else { 'Collapsed' }
  }
  $justOpened = ($now - $script:startedAt) -lt $GRACE
  # (Never hidden while the style picker is open, so you can see the style you pick.)
  # (A note keeps it showing until you dismiss it.)
  Set-WindowShown (-not ($shown.Count -eq 0 -and $script:notices.Count -eq 0 -and -not $script:noteUndo -and $prefs.hideIdle -and -not $Demo -and -not $justOpened -and -not $script:pick)) $now
  if ($active.Count -eq 0) { $script:est = @{} }
}

# The window fades in (200ms) when Claude starts and out (180ms) when it hides while idle.
$script:winHideAt = $null
function Set-WindowShown([bool]$show, [double]$now) {
  if ($show) {
    if ($window.Visibility -ne 'Visible' -or $script:winHideAt) {
      $script:winHideAt = $null
      if ($window.Visibility -ne 'Visible') { $window.BeginAnimation($P_Opacity, $null); $window.Opacity = 0; $window.Visibility = 'Visible' }
      Move-To $window $P_Opacity 1 200
    }
  } elseif ($window.Visibility -eq 'Visible') {
    if (-not $script:winHideAt) { Move-To $window $P_Opacity 0 180; $script:winHideAt = $now + 200 }
    elseif ($now -ge $script:winHideAt) { $window.Visibility = 'Hidden'; $script:winHideAt = $null }
  }
}

# ---------- snapshot (preview pictures) ----------
if ($Snapshot) {
  New-Item -ItemType Directory -Force -Path $Snapshot | Out-Null
  $n = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  $fake = @{ sessions = @{
    video = @{ cwd = 'C:\Projects\video-project'; title = 'Render the product intro video in 4K'; updatedAt = $n
      turnStartedAt = $n - 26000; turnEstimateMs = 40000
      steps = @{ v3 = @{ cat = 'render'; label = 'Rendering (ffmpeg)'; detail = 'Render frames into intro-4k.mp4'; startedAt = $n - 17000; estimateMs = 13000 } }
      log = @(
        @{ cat = 'read'; label = 'Reading'; detail = 'timeline.json'; startedAt = $n - 24500; endedAt = $n - 23000; ok = $true },
        @{ cat = 'edit'; label = 'Editing'; detail = 'render-settings.json'; startedAt = $n - 21000; endedAt = $n - 19500; ok = $true }) }
    form = @{ cwd = 'C:\Projects\website'; title = 'Fix the contact form validation'; updatedAt = $n
      turnStartedAt = $n - 15000; turnEstimateMs = 40000
      steps = @{ f5 = @{ cat = 'run'; label = 'Running npm'; detail = 'Run the test suite again'; startedAt = $n - 2500; estimateMs = 5000 } }
      log = @(
        @{ cat = 'read'; label = 'Searching code'; detail = 'validateEmail'; startedAt = $n - 13800; endedAt = $n - 12300; ok = $true },
        @{ cat = 'edit'; label = 'Editing'; detail = 'contact.js'; startedAt = $n - 10500; endedAt = $n - 8500; ok = $true },
        @{ cat = 'run'; label = 'Running npm'; detail = 'Run the test suite'; startedAt = $n - 8500; endedAt = $n - 4000; ok = $false },
        @{ cat = 'edit'; label = 'Editing'; detail = 'contact.js'; startedAt = $n - 4000; endedAt = $n - 2500; ok = $true }) }
  } }
  $stateFile = Join-Path $Snapshot 'sample-state.json'
  $fake | ConvertTo-Json -Depth 8 | Set-Content -Path $stateFile -Encoding utf8
  $window.ShowActivated = $false
  $window.Show()
  if ($StylePreviews) {
    # The style picker's previews: every style in every theme, cropped to the window, at 1.5x for sharp screens.
    foreach ($th in $themes.Keys) {
      foreach ($sn in $styles.Keys) {
        $st = $styles[$sn]
        Set-Theme $th $false
        $prefs.details = if ($null -ne $st.details) { $st.details } else { $true }
        $prefs.progressOnly = $st.progressOnly
        Set-Mini $st.mini $false
        # Fresh cards for each picture, so nothing carries over from the last style.
        $script:cards = @{}; $script:seen = @{}; $script:seenN = 0; $script:order = ''; $ui.Sessions.Children.Clear(); $script:est = @{}
        foreach ($i in 1..3) { Update-View; $window.UpdateLayout() }
        $k = 1.5
        $w = [math]::Ceiling($window.ActualWidth); $h = [math]::Ceiling($window.ActualHeight)
        $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]($w * $k), [int]($h * $k), (96 * $k), (96 * $k), [System.Windows.Media.PixelFormats]::Pbgra32)
        $rtb.Render($window)
        $p = $ui.Shell.TranslatePoint((New-Object System.Windows.Point(0, 0)), $window)
        $x = [math]::Max(0, [math]::Floor(($p.X - 14) * $k)); $y = [math]::Max(0, [math]::Floor(($p.Y - 14) * $k))
        $cw = [math]::Min($rtb.PixelWidth - $x, [math]::Ceiling(($ui.Shell.ActualWidth + 28) * $k))
        $ch = [math]::Min($rtb.PixelHeight - $y, [math]::Ceiling(($ui.Shell.ActualHeight + 28) * $k))
        $crop = New-Object System.Windows.Media.Imaging.CroppedBitmap($rtb, (New-Object System.Windows.Int32Rect([int]$x, [int]$y, [int]$cw, [int]$ch)))
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($crop))
        $out = Join-Path $Snapshot "style-$sn-$th.png"
        $fs = [System.IO.File]::Create($out); $enc.Save($fs); $fs.Close()
        Write-Output "Saved $out"
      }
    }
    $window.Close()
    Remove-Item -LiteralPath $stateFile -ErrorAction SilentlyContinue
    exit 0
  }
  $backdrop =New-Object System.Windows.Media.LinearGradientBrush((New-Color '#FF3A4150'), (New-Color '#FF1C2029'), 90.0)
  foreach ($name in @($themes.Keys) + 'DADA-mini') {
    if ($name -eq 'DADA-mini') { Set-Theme 'DADA' $false; Set-Mini $true $false } else { Set-Mini $false $false; Set-Theme $name $false }
    $script:est = @{}
    foreach ($i in 1..3) { Update-View; $window.UpdateLayout() }
    # The whole window, glow margin included, on a transparent background (sits cleanly on light or dark pages).
    $w = [math]::Ceiling($window.ActualWidth); $h = [math]::Ceiling($window.ActualHeight)
    $rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap(($w * 2), ($h * 2), 192, 192, [System.Windows.Media.PixelFormats]::Pbgra32)
    $rtb.Render($window)
    $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
    $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
    $out = Join-Path $Snapshot "theme-$name.png"
    $fs = [System.IO.File]::Create($out); $enc.Save($fs); $fs.Close()
    Write-Output "Saved $out"
  }
  $window.Close()
  exit 0
}

$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromMilliseconds(500)
$script:lastError = $null
$script:lastViewAt = 0.0
$timer.Add_Tick({
  # Opened again while already running: show the window (for the usual few seconds if Claude is idle).
  # Start menu > Claude Progress while running: show the window and open Settings in front.
  if ($script:styleSignal -and $script:styleSignal.WaitOne(0)) {
    $script:startedAt = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    try { Show-Settings $false $true } catch { Write-UiError $_ }
  }
  try { [void](Use-PickerNote $true) } catch { Write-UiError $_ }
  if ($script:showSignal -and $script:showSignal.WaitOne(0)) {
    $script:startedAt = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
    try { $window.Activate() | Out-Null } catch {}
  }
  # While something is moving, skip this refresh (nothing new to show, and it would steal frames).
  $tv = [double][DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
  if ($tv -lt $script:animUntil -and ($tv - $script:lastViewAt) -lt 1000 -and -not (Test-StateChanged)) { return }
  $script:lastViewAt = $tv
  $script:inView = $true
  try { Update-View } catch {
    $msg = "$($_.Exception.Message) @ line $($_.InvocationInfo.ScriptLineNumber)"
    # (Nothing may escape this handler: a timer whose Tick throws never fires again, and the window would freeze.)
    if ($msg -ne $script:lastError) { $script:lastError = $msg; try { Add-Content -Path (Join-Path $root 'window-errors.log') -Value "$(Get-Date -Format s) $msg" } catch {} }
  }
  $script:inView = $false; try { Invoke-AnimQueue } catch { Write-UiError $_ }
  # A screen unplugged, or the taskbar or resolution changed: keep the window on screen and no taller than it.
  if (($tv - $script:lastPlaceAt) -gt 2000) { $script:lastPlaceAt = $tv; try { Set-WindowTop } catch {} }
})
$script:lastPlaceAt = 0

# ---------- performance modes ----------
# Frees memory the window is not using and hands it back to Windows.
function Invoke-Trim {
  [System.GC]::Collect(); [System.GC]::WaitForPendingFinalizers(); [System.GC]::Collect()
  [void][ClaudeProgress.Mem]::EmptyWorkingSet([System.Diagnostics.Process]::GetCurrentProcess().Handle)
}
$trimTimer = New-Object System.Windows.Threading.DispatcherTimer
$trimTimer.Add_Tick({ try { Invoke-Trim } catch {} })
function Set-Mode([string]$name, [bool]$save = $true) {
  if (-not $modes.Contains($name)) { $name = 'Neutral' }
  $m = $modes[$name]
  $script:perf = $m
  $script:LEAD = $m.refresh + 100
  $timer.Interval = [TimeSpan]::FromMilliseconds($m.refresh)
  if ($m.glow) { $ui.GlowLayer.Visibility = 'Visible' } else { $ui.GlowLayer.Visibility = 'Collapsed' }
  $trimTimer.Stop()
  if ($m.trim -gt 0) { $trimTimer.Interval = [TimeSpan]::FromSeconds($m.trim); $trimTimer.Start() }
  $ui.ModeSaver.IsChecked = ($name -eq 'Saver'); $ui.ModeNeutral.IsChecked = ($name -eq 'Neutral'); $ui.ModeFull.IsChecked = ($name -eq 'Full')
  # Restart the pulse with the new settings, and trim straight away when switching to Saver.
  foreach ($c in $script:cards.Values) { if ($c.pulsing) { $c.pulsing = $false } }
  if ($name -eq 'Saver') { try { Invoke-Trim } catch {} }
  if ($save) { $prefs.mode = $name; Save-Prefs }
  Request-SettingsSync
}
$ui.ModeSaver.Add_Click({ Set-Mode 'Saver' })
$ui.ModeNeutral.Add_Click({ Set-Mode 'Neutral' })
$ui.ModeFull.Add_Click({ Set-Mode 'Full' })
Set-Mode ([string]$prefs.mode) $false
# A first trim once the window has settled.
# Heartbeat: when a Claude session starts, hook.js opens the window only if this file is stale (not running).
if (-not $Demo -and -not $Snapshot -and -not $SelfTest) {
  $aliveFile = Join-Path $root 'alive'
  $heart = New-Object System.Windows.Threading.DispatcherTimer
  $heart.Interval = [TimeSpan]::FromSeconds(5)
  $heart.Add_Tick({ try { [System.IO.File]::WriteAllText($aliveFile, '') } catch {} })
  $heart.Start()
  try { [System.IO.File]::WriteAllText($aliveFile, '') } catch {}
  # Running again (however it was opened): a waiting crash note is handled, so closing it later stays
  # closed. (Its count stays, so a crash loop is still capped at 3 restarts an hour.)
  try {
    $cf = Join-Path $root 'crashed'
    if (Test-Path -LiteralPath $cf) {
      $c0 = [IO.File]::ReadAllText($cf) | ConvertFrom-Json
      $note = @{ at = [double]$c0.at; tries = [int]$c0.tries; launchedAt = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds() }
      [IO.File]::WriteAllText($cf, ($note | ConvertTo-Json -Compress))
    }
  } catch {}
}

$firstTrim = New-Object System.Windows.Threading.DispatcherTimer
$firstTrim.Interval = [TimeSpan]::FromSeconds(5)
$firstTrim.Add_Tick({ $firstTrim.Stop(); if ($script:perf.trim -gt 0) { try { Invoke-Trim } catch {} } })
$firstTrim.Start()

# The demo also shows minimize: it folds down at ~22s and opens back up at ~27s.
if ($Demo) {
  $script:demoStep = 0
  $demoTimer = New-Object System.Windows.Threading.DispatcherTimer
  $demoTimer.Interval = [TimeSpan]::FromSeconds(22)
  $demoTimer.Add_Tick({
    try {
      if ($script:demoStep -eq 0) { Set-Mini $true; $demoTimer.Interval = [TimeSpan]::FromSeconds(5); $script:demoStep = 1 }
      else { Set-Mini $false; $demoTimer.Stop() }
    } catch { Write-UiError $_; $demoTimer.Stop() }
  })
  $demoTimer.Start()
}

$window.Add_Loaded({
  if ($null -ne $prefs.left -and $null -ne $prefs.top) { $window.Left = $prefs.left; $window.Top = $prefs.top; $script:homeTop = [double]$prefs.top; $script:homeRight = if ($null -ne $prefs.right) { [double]$prefs.right } else { [double]$prefs.left + $window.ActualWidth }; Set-WindowTop
    # A place saved on a screen that isn't there any more: start from where it landed instead.
    $wa0 = Get-WorkArea; if ($script:homeTop -lt $wa0.Top -or $script:homeTop -gt $wa0.Bottom + 1) { $script:homeTop = $window.Top }
    if ($prefs.corner) { $script:homeCorner = $true; $script:homeTop = $wa0.Bottom; Set-WindowTop }   # in the corner: the bottom of this screen, as it is now
    if ($script:homeRight -lt $wa0.Left + 40 -or $script:homeRight -gt $wa0.Right) { $script:homeRight = $window.Left + $window.ActualWidth }
  } else { Move-ToCorner }
  try { Update-View } catch {}
  $timer.Start()
  # Build one note out of sight once the window is idle: PowerShell compiles code the first time it runs,
  # so the first real note would otherwise cost a long pause just as it should be growing in.
  if (-not $Snapshot) { [void]$window.Dispatcher.BeginInvoke([Action]{ try { $w = @{ key = 'warm-up' }; New-NoticeEl $w; [void](Get-NaturalHeight $w.el) } catch {} }, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle) }
  try { Set-ChatWatch ([bool]$prefs.chats) } catch { Write-UiError $_ }
  # First start: show Settings once, quietly (it is always behind the gear and the Start menu).
  try {
    if ($Settings) { [void](Use-PickerNote $false); Show-Settings $false $true }
    elseif (-not $Demo -and -not (Use-PickerNote $true) -and -not $prefs.pickerSeen) { Show-Settings $true $false }
  } catch { Write-UiError $_ }
})
# On Exit, let go of the single-copy lock at once, so reopening straight away works.
$window.Add_Closed({
  $timer.Stop()
  # Closed on purpose: say so at once (no 20 s wait), so a new Claude session can open it again right away.
  if ($aliveFile) { try { $heart.Stop() } catch {}; Remove-Item -LiteralPath $aliveFile -Force -ErrorAction SilentlyContinue }
  if ($script:chatWatch -and -not $script:chatWatch.HasExited) { try { $script:chatWatch.Kill() } catch {} }
  if ($script:mutex) { try { $script:mutex.ReleaseMutex() } catch {}; try { $script:mutex.Dispose() } catch {}; $script:mutex = $null }
})

$app = New-Object System.Windows.Application
$app.ShutdownMode = 'OnMainWindowClose'
# A mistake in any click, hover or menu handler is logged and the window keeps running.
$app.Add_DispatcherUnhandledException({
  param($sender, $ev)
  try { Add-Content -Path (Join-Path $root 'window-errors.log') -Value "$(Get-Date -Format s) handled: $($ev.Exception.Message)" } catch {}
  $ev.Handled = $true
})
[void]$app.Run($window)
