#requires -Version 5.1
<#
.SYNOPSIS
  Copia y restaura impresoras, puertos, configuraciones y controladores en Windows.
.DESCRIPTION
  Utilidad pensada para ejecutarse antes y despues de reinstalar Windows.
  Usa PrintBRM como metodo principal y guarda inventarios PowerShell y controladores
  de terceros como respaldo adicional.
#>

$ErrorActionPreference = 'Stop'
$script:ProgramVersion = '1.0.0'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-IsAdministrator)) {
    try {
        $arguments = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $PSCommandPath
        Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -Verb RunAs | Out-Null
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            'El programa necesita permisos de administrador para guardar o restaurar impresoras.',
            'Permisos necesarios',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
    }
    exit
}

[System.Windows.Forms.Application]::EnableVisualStyles()

$script:ScriptRoot = Split-Path -Parent $PSCommandPath
$script:BackupRoot = Join-Path $script:ScriptRoot 'Copias'
$script:CurrentLogPath = $null
$script:BackupMap = @{}
New-Item -ItemType Directory -Path $script:BackupRoot -Force | Out-Null

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO','OK','AVISO','ERROR')][string]$Level = 'INFO'
    )

    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message

    if ($script:TxtLog -and -not $script:TxtLog.IsDisposed) {
        $script:TxtLog.AppendText($line + [Environment]::NewLine)
        $script:TxtLog.SelectionStart = $script:TxtLog.TextLength
        $script:TxtLog.ScrollToCaret()
        [System.Windows.Forms.Application]::DoEvents()
    }

    if ($script:CurrentLogPath) {
        try {
            Add-Content -LiteralPath $script:CurrentLogPath -Value $line -Encoding UTF8
        }
        catch {
            # No se interrumpe la operacion por un fallo de escritura del registro.
        }
    }
}

function Get-PrintBrmPath {
    $candidates = @(
        (Join-Path $env:WINDIR 'System32\spool\tools\PrintBrm.exe'),
        (Join-Path $env:WINDIR 'Sysnative\spool\tools\PrintBrm.exe'),
        (Join-Path $env:WINDIR 'System32\PrintBrm.exe')
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    return $null
}

function Invoke-ExternalCommand {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$Description
    )

    $tempBase = Join-Path $env:TEMP ('GestorImpresoras_{0}' -f ([Guid]::NewGuid().ToString('N')))
    $stdout = $tempBase + '.out.txt'
    $stderr = $tempBase + '.err.txt'

    Write-Log "$Description..."

    try {
        $process = Start-Process -FilePath $FilePath `
            -ArgumentList $Arguments `
            -Wait `
            -PassThru `
            -WindowStyle Hidden `
            -RedirectStandardOutput $stdout `
            -RedirectStandardError $stderr

        if (Test-Path -LiteralPath $stdout) {
            Get-Content -LiteralPath $stdout -ErrorAction SilentlyContinue | ForEach-Object {
                if (-not [string]::IsNullOrWhiteSpace($_)) { Write-Log $_ }
            }
        }
        if (Test-Path -LiteralPath $stderr) {
            Get-Content -LiteralPath $stderr -ErrorAction SilentlyContinue | ForEach-Object {
                if (-not [string]::IsNullOrWhiteSpace($_)) { Write-Log $_ 'AVISO' }
            }
        }

        if ($process.ExitCode -eq 0) {
            Write-Log "$Description completado." 'OK'
        }
        else {
            Write-Log "$Description termino con codigo $($process.ExitCode)." 'AVISO'
        }

        return $process.ExitCode
    }
    catch {
        Write-Log "$Description fallo: $($_.Exception.Message)" 'ERROR'
        return -1
    }
    finally {
        Remove-Item -LiteralPath $stdout, $stderr -Force -ErrorAction SilentlyContinue
    }
}

function Set-UiBusy {
    param([bool]$Busy)

    $script:BtnBackup.Enabled = -not $Busy
    $script:BtnRestore.Enabled = -not $Busy
    $script:BtnRestoreOther.Enabled = -not $Busy
    $script:BtnOpen.Enabled = -not $Busy
    $script:BtnRefresh.Enabled = -not $Busy
    $script:LstBackups.Enabled = -not $Busy
    $script:ChkDrivers.Enabled = -not $Busy

    if ($Busy) {
        $script:Progress.Style = [System.Windows.Forms.ProgressBarStyle]::Marquee
        $script:Progress.MarqueeAnimationSpeed = 25
        $script:Form.UseWaitCursor = $true
    }
    else {
        $script:Progress.MarqueeAnimationSpeed = 0
        $script:Progress.Style = [System.Windows.Forms.ProgressBarStyle]::Blocks
        $script:Progress.Value = 0
        $script:Form.UseWaitCursor = $false
    }

    [System.Windows.Forms.Application]::DoEvents()
}

function Refresh-BackupList {
    $script:LstBackups.Items.Clear()
    $script:BackupMap = @{}

    $folders = Get-ChildItem -LiteralPath $script:BackupRoot -Directory -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending

    foreach ($folder in $folders) {
        $displayName = '{0}   ({1})' -f $folder.Name, $folder.LastWriteTime.ToString('dd/MM/yyyy HH:mm')
        $script:BackupMap[$displayName] = $folder.FullName
        [void]$script:LstBackups.Items.Add($displayName)
    }

    if ($script:LstBackups.Items.Count -gt 0) {
        $script:LstBackups.SelectedIndex = 0
    }
}

function Export-PrinterInventory {
    param([Parameter(Mandatory = $true)][string]$Destination)

    Import-Module PrintManagement -ErrorAction Stop

    Write-Log 'Leyendo impresoras instaladas...'
    $printers = @(Get-Printer -Full -ErrorAction Stop)
    $printers | Export-Clixml -LiteralPath (Join-Path $Destination 'Impresoras.xml') -Depth 8
    $printers | Select-Object Name, DriverName, PortName, Type, Shared, ShareName, Published, Location, Comment, ComputerName |
        Export-Csv -LiteralPath (Join-Path $Destination 'Impresoras_legible.csv') -NoTypeInformation -Encoding UTF8
    Write-Log "Se han inventariado $($printers.Count) impresoras." 'OK'

    Write-Log 'Leyendo puertos de impresion...'
    $ports = @(Get-PrinterPort -ErrorAction Stop)
    $ports | Export-Clixml -LiteralPath (Join-Path $Destination 'Puertos.xml') -Depth 8
    $ports | Export-Csv -LiteralPath (Join-Path $Destination 'Puertos_legible.csv') -NoTypeInformation -Encoding UTF8
    Write-Log "Se han inventariado $($ports.Count) puertos." 'OK'

    Write-Log 'Leyendo controladores de impresora...'
    $drivers = @(Get-PrinterDriver -ErrorAction Stop)
    $drivers | Export-Clixml -LiteralPath (Join-Path $Destination 'ControladoresImpresora.xml') -Depth 8
    $drivers | Select-Object Name, Manufacturer, MajorVersion, PrinterEnvironment, InfPath, DriverPath, ConfigFile, DataFile |
        Export-Csv -LiteralPath (Join-Path $Destination 'ControladoresImpresora_legible.csv') -NoTypeInformation -Encoding UTF8
    Write-Log "Se han inventariado $($drivers.Count) controladores de impresora." 'OK'

    Write-Log 'Guardando configuraciones de papel, color y doble cara...'
    $configurations = foreach ($printer in $printers) {
        try {
            $configuration = Get-PrintConfiguration -PrinterName $printer.Name -ErrorAction Stop
            [PSCustomObject]@{
                PrinterName  = $printer.Name
                Collate      = $configuration.Collate
                Color        = $configuration.Color
                DuplexingMode = [string]$configuration.DuplexingMode
                PaperSize    = [string]$configuration.PaperSize
                NUp          = $configuration.NUp
            }
        }
        catch {
            Write-Log "No se pudo leer la configuracion de '$($printer.Name)': $($_.Exception.Message)" 'AVISO'
        }
    }
    @($configurations) | Export-Clixml -LiteralPath (Join-Path $Destination 'Configuraciones.xml') -Depth 5

    Write-Log 'Guardando propiedades adicionales de las impresoras...'
    $properties = foreach ($printer in $printers) {
        try {
            Get-PrinterProperty -PrinterName $printer.Name -ErrorAction Stop |
                Select-Object @{Name='PrinterName';Expression={$printer.Name}}, PropertyName, Type, Value
        }
        catch {
            Write-Log "No se pudieron leer propiedades adicionales de '$($printer.Name)'." 'AVISO'
        }
    }
    @($properties) | Export-Clixml -LiteralPath (Join-Path $Destination 'PropiedadesImpresoras.xml') -Depth 6

    Write-Log 'Guardando impresora predeterminada...'
    $defaultPrinter = Get-CimInstance -ClassName Win32_Printer -ErrorAction SilentlyContinue |
        Where-Object { $_.Default } |
        Select-Object -First 1 -ExpandProperty Name
    if ($defaultPrinter) {
        Set-Content -LiteralPath (Join-Path $Destination 'ImpresoraPredeterminada.txt') -Value $defaultPrinter -Encoding UTF8
        Write-Log "Impresora predeterminada: $defaultPrinter" 'OK'
    }

    Get-CimInstance -ClassName Win32_Printer -ErrorAction SilentlyContinue |
        Select-Object Name, DeviceID, DriverName, PortName, Network, Local, Shared, ShareName, SystemName, Default |
        Export-Clixml -LiteralPath (Join-Path $Destination 'Impresoras_WMI.xml') -Depth 5

    return $printers.Count
}

function New-PrinterBackup {
    $timestamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
    $computer = if ($env:COMPUTERNAME) { $env:COMPUTERNAME } else { 'EQUIPO' }
    $backupFolder = Join-Path $script:BackupRoot ("{0}_{1}" -f $computer, $timestamp)
    $inventoryFolder = Join-Path $backupFolder 'Inventario'
    $driverFolder = Join-Path $backupFolder 'Controladores'

    New-Item -ItemType Directory -Path $inventoryFolder -Force | Out-Null
    $script:CurrentLogPath = Join-Path $backupFolder 'Registro_Copia.txt'

    Write-Log "Iniciando copia en: $backupFolder"

    $manifest = [ordered]@{
        ProgramVersion = $script:ProgramVersion
        ComputerName = $computer
        CreatedAt = (Get-Date).ToString('o')
        WindowsCaption = $null
        WindowsVersion = $null
        WindowsBuild = $null
        PrinterCount = 0
        PrintBrmAvailable = $false
        PrintBrmSucceeded = $false
        DriverExportRequested = [bool]$script:ChkDrivers.Checked
        DriverExportSucceeded = $false
        Completed = $false
    }

    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
        if ($os) {
            $manifest.WindowsCaption = $os.Caption
            $manifest.WindowsVersion = $os.Version
            $manifest.WindowsBuild = $os.BuildNumber
            $os | Select-Object Caption, Version, BuildNumber, OSArchitecture, InstallDate, LastBootUpTime |
                Export-Clixml -LiteralPath (Join-Path $inventoryFolder 'Sistema.xml') -Depth 4
        }

        $manifest.PrinterCount = Export-PrinterInventory -Destination $inventoryFolder

        $printBrm = Get-PrintBrmPath
        if ($printBrm) {
            $manifest.PrintBrmAvailable = $true
            $exportFile = Join-Path $backupFolder 'Impresoras.printerExport'
            $exitCode = Invoke-ExternalCommand -FilePath $printBrm `
                -Arguments @('-b', '-f', ('"{0}"' -f $exportFile)) `
                -Description 'Copia principal de impresoras con PrintBRM'

            if (($exitCode -eq 0) -and (Test-Path -LiteralPath $exportFile) -and ((Get-Item -LiteralPath $exportFile).Length -gt 0)) {
                $manifest.PrintBrmSucceeded = $true
                $hash = Get-FileHash -LiteralPath $exportFile -Algorithm SHA256
                Set-Content -LiteralPath (Join-Path $backupFolder 'SHA256_Impresoras.txt') `
                    -Value ("{0}  {1}" -f $hash.Hash, $hash.Path) -Encoding ASCII
                Write-Log 'El archivo principal de migracion se ha creado y verificado.' 'OK'
            }
            else {
                Write-Log 'PrintBRM no genero un archivo valido. Se conservara el inventario alternativo.' 'AVISO'
            }
        }
        else {
            Write-Log 'PrintBRM no esta disponible en esta edicion de Windows. Se usara la copia alternativa.' 'AVISO'
        }

        if ($script:ChkDrivers.Checked) {
            New-Item -ItemType Directory -Path $driverFolder -Force | Out-Null
            $pnputil = Join-Path $env:WINDIR 'System32\pnputil.exe'
            $driverExit = Invoke-ExternalCommand -FilePath $pnputil `
                -Arguments @('/export-driver', '*', ('"{0}"' -f $driverFolder)) `
                -Description 'Exportacion de controladores de terceros'

            $infCount = @(Get-ChildItem -LiteralPath $driverFolder -Filter '*.inf' -Recurse -ErrorAction SilentlyContinue).Count
            if (($driverExit -eq 0) -and ($infCount -gt 0)) {
                $manifest.DriverExportSucceeded = $true
                Write-Log "Se han guardado $infCount paquetes INF de controladores." 'OK'
            }
            else {
                Write-Log 'No se pudieron guardar todos los controladores. La copia PrintBRM puede seguir siendo valida.' 'AVISO'
            }
        }

        $manifest.Completed = $true
    }
    catch {
        Write-Log "La copia encontro un error: $($_.Exception.Message)" 'ERROR'
        throw
    }
    finally {
        $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $backupFolder 'Manifiesto.json') -Encoding UTF8
        $totalBytes = (Get-ChildItem -LiteralPath $backupFolder -File -Recurse -ErrorAction SilentlyContinue |
            Measure-Object -Property Length -Sum).Sum
        if (-not $totalBytes) { $totalBytes = 0 }
        $totalMb = [Math]::Round($totalBytes / 1MB, 2)
        Write-Log "Tamano total de la copia: $totalMb MB"
    }

    Refresh-BackupList
    return $backupFolder
}

function Install-BackupDrivers {
    param([Parameter(Mandatory = $true)][string]$BackupFolder)

    $driverFolder = Join-Path $BackupFolder 'Controladores'
    if (-not (Test-Path -LiteralPath $driverFolder)) {
        Write-Log 'La copia no contiene una carpeta adicional de controladores.' 'AVISO'
        return
    }

    $infFiles = @(Get-ChildItem -LiteralPath $driverFolder -Filter '*.inf' -Recurse -ErrorAction SilentlyContinue)
    if ($infFiles.Count -eq 0) {
        Write-Log 'No se encontraron archivos INF en la copia de controladores.' 'AVISO'
        return
    }

    $pnputil = Join-Path $env:WINDIR 'System32\pnputil.exe'
    [void](Invoke-ExternalCommand -FilePath $pnputil `
        -Arguments @('/add-driver', ('"{0}\*.inf"' -f $driverFolder), '/subdirs', '/install') `
        -Description 'Instalacion de controladores guardados')
}

function Restore-PrinterFallback {
    param([Parameter(Mandatory = $true)][string]$BackupFolder)

    $inventoryFolder = Join-Path $BackupFolder 'Inventario'
    $printerFile = Join-Path $inventoryFolder 'Impresoras.xml'
    $portFile = Join-Path $inventoryFolder 'Puertos.xml'
    $driverFile = Join-Path $inventoryFolder 'ControladoresImpresora.xml'
    $configurationFile = Join-Path $inventoryFolder 'Configuraciones.xml'

    if (-not (Test-Path -LiteralPath $printerFile)) {
        Write-Log 'No existe el inventario alternativo de impresoras.' 'ERROR'
        return $false
    }

    Import-Module PrintManagement -ErrorAction Stop
    Write-Log 'Iniciando restauracion alternativa mediante PowerShell...' 'AVISO'

    if (Test-Path -LiteralPath $portFile) {
        $ports = @(Import-Clixml -LiteralPath $portFile)
        foreach ($port in $ports) {
            try {
                if (Get-PrinterPort -Name $port.Name -ErrorAction SilentlyContinue) { continue }

                if ($port.PrinterHostAddress) {
                    $parameters = @{
                        Name = [string]$port.Name
                        PrinterHostAddress = [string]$port.PrinterHostAddress
                        ErrorAction = 'Stop'
                    }
                    if ($port.PortNumber) { $parameters.PortNumber = [int]$port.PortNumber }
                    Add-PrinterPort @parameters
                    Write-Log "Puerto TCP/IP restaurado: $($port.Name)" 'OK'
                }
                elseif (($port.Name -like 'COM*') -or ($port.Name -like 'LPT*') -or ($port.Name -eq 'FILE:')) {
                    Add-PrinterPort -Name ([string]$port.Name) -ErrorAction Stop
                    Write-Log "Puerto local restaurado: $($port.Name)" 'OK'
                }
                else {
                    Write-Log "El puerto '$($port.Name)' depende de Windows o del dispositivo y no se creo manualmente." 'AVISO'
                }
            }
            catch {
                Write-Log "No se pudo crear el puerto '$($port.Name)': $($_.Exception.Message)" 'AVISO'
            }
        }
    }

    if (Test-Path -LiteralPath $driverFile) {
        $printerDrivers = @(Import-Clixml -LiteralPath $driverFile)
        foreach ($driver in $printerDrivers) {
            try {
                if (-not (Get-PrinterDriver -Name $driver.Name -ErrorAction SilentlyContinue)) {
                    Add-PrinterDriver -Name ([string]$driver.Name) -ErrorAction Stop
                    Write-Log "Controlador registrado: $($driver.Name)" 'OK'
                }
            }
            catch {
                Write-Log "No se pudo registrar el controlador '$($driver.Name)': $($_.Exception.Message)" 'AVISO'
            }
        }
    }

    $printers = @(Import-Clixml -LiteralPath $printerFile)
    foreach ($printer in $printers) {
        try {
            if (Get-Printer -Name $printer.Name -ErrorAction SilentlyContinue) {
                Write-Log "La impresora '$($printer.Name)' ya existe; no se duplica."
                continue
            }

            if ([string]$printer.Name -like '\\*') {
                Add-Printer -ConnectionName ([string]$printer.Name) -ErrorAction Stop
                Write-Log "Conexion de red restaurada: $($printer.Name)" 'OK'
                continue
            }

            if (-not $printer.DriverName -or -not $printer.PortName) {
                Write-Log "Faltan datos para recrear '$($printer.Name)'." 'AVISO'
                continue
            }

            Add-Printer -Name ([string]$printer.Name) `
                -DriverName ([string]$printer.DriverName) `
                -PortName ([string]$printer.PortName) `
                -ErrorAction Stop

            $setParameters = @{ Name = [string]$printer.Name; ErrorAction = 'SilentlyContinue' }
            if ($null -ne $printer.Comment) { $setParameters.Comment = [string]$printer.Comment }
            if ($null -ne $printer.Location) { $setParameters.Location = [string]$printer.Location }
            if ($null -ne $printer.Shared) { $setParameters.Shared = [bool]$printer.Shared }
            if ($printer.ShareName) { $setParameters.ShareName = [string]$printer.ShareName }
            Set-Printer @setParameters

            Write-Log "Impresora restaurada: $($printer.Name)" 'OK'
        }
        catch {
            Write-Log "No se pudo restaurar '$($printer.Name)': $($_.Exception.Message)" 'AVISO'
        }
    }

    if (Test-Path -LiteralPath $configurationFile) {
        $configurations = @(Import-Clixml -LiteralPath $configurationFile)
        foreach ($configuration in $configurations) {
            try {
                if (-not (Get-Printer -Name $configuration.PrinterName -ErrorAction SilentlyContinue)) { continue }

                $parameters = @{
                    PrinterName = [string]$configuration.PrinterName
                    ErrorAction = 'Stop'
                }
                if ($null -ne $configuration.Collate) { $parameters.Collate = [bool]$configuration.Collate }
                if ($null -ne $configuration.Color) { $parameters.Color = [bool]$configuration.Color }
                if ($configuration.DuplexingMode) { $parameters.DuplexingMode = [string]$configuration.DuplexingMode }
                if ($configuration.PaperSize) { $parameters.PaperSize = [string]$configuration.PaperSize }
                if ($null -ne $configuration.NUp) { $parameters.NUp = [int]$configuration.NUp }
                Set-PrintConfiguration @parameters
            }
            catch {
                Write-Log "No se pudo aplicar toda la configuracion a '$($configuration.PrinterName)'." 'AVISO'
            }
        }
    }

    return $true
}

function Restore-DefaultPrinter {
    param([Parameter(Mandatory = $true)][string]$BackupFolder)

    $defaultFile = Join-Path (Join-Path $BackupFolder 'Inventario') 'ImpresoraPredeterminada.txt'
    if (-not (Test-Path -LiteralPath $defaultFile)) { return }

    $defaultPrinter = (Get-Content -LiteralPath $defaultFile -Raw -ErrorAction SilentlyContinue).Trim()
    if (-not $defaultPrinter) { return }

    try {
        if (Get-Printer -Name $defaultPrinter -ErrorAction SilentlyContinue) {
            $network = New-Object -ComObject WScript.Network
            $network.SetDefaultPrinter($defaultPrinter)
            Write-Log "Impresora predeterminada restaurada: $defaultPrinter" 'OK'
        }
        else {
            Write-Log "La impresora predeterminada guardada '$defaultPrinter' no esta instalada." 'AVISO'
        }
    }
    catch {
        Write-Log "No se pudo establecer la impresora predeterminada: $($_.Exception.Message)" 'AVISO'
    }
}

function Restore-PrinterBackup {
    param([Parameter(Mandatory = $true)][string]$BackupFolder)

    if (-not (Test-Path -LiteralPath $BackupFolder)) {
        throw 'La carpeta de copia seleccionada no existe.'
    }

    $script:CurrentLogPath = Join-Path $BackupFolder ('Registro_Restauracion_{0}.txt' -f (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'))
    Write-Log "Iniciando restauracion desde: $BackupFolder"

    try {
        Set-Service -Name Spooler -StartupType Automatic -ErrorAction SilentlyContinue
        Start-Service -Name Spooler -ErrorAction Stop
        Write-Log 'Servicio Cola de impresion iniciado.' 'OK'

        Install-BackupDrivers -BackupFolder $BackupFolder

        $restoredWithPrintBrm = $false
        $printBrmBackup = Join-Path $BackupFolder 'Impresoras.printerExport'
        $printBrm = Get-PrintBrmPath

        if ($printBrm -and (Test-Path -LiteralPath $printBrmBackup)) {
            $exitCode = Invoke-ExternalCommand -FilePath $printBrm `
                -Arguments @('-r', '-f', ('"{0}"' -f $printBrmBackup), '-o', 'force', '-noacl') `
                -Description 'Restauracion principal de impresoras con PrintBRM'
            if ($exitCode -eq 0) {
                $restoredWithPrintBrm = $true
            }
        }
        elseif (-not $printBrm) {
            Write-Log 'PrintBRM no esta disponible en el Windows nuevo.' 'AVISO'
        }
        else {
            Write-Log 'La copia no contiene el archivo principal PrintBRM.' 'AVISO'
        }

        if (-not $restoredWithPrintBrm) {
            [void](Restore-PrinterFallback -BackupFolder $BackupFolder)
        }

        Restart-Service -Name Spooler -Force -ErrorAction SilentlyContinue
        Restore-DefaultPrinter -BackupFolder $BackupFolder

        Write-Log 'Restauracion terminada. Revise las impresoras y haga una pagina de prueba.' 'OK'
        Write-Log 'Las impresoras USB pueden necesitar que se conecte de nuevo el cable para que Windows detecte el dispositivo.' 'AVISO'
        return $true
    }
    catch {
        Write-Log "La restauracion encontro un error: $($_.Exception.Message)" 'ERROR'
        throw
    }
}

# ----------------------------- Interfaz grafica -----------------------------
$script:Form = New-Object System.Windows.Forms.Form
$script:Form.Text = 'Copia y restauracion de impresoras'
$script:Form.StartPosition = 'CenterScreen'
$script:Form.Size = New-Object System.Drawing.Size(820, 650)
$script:Form.MinimumSize = New-Object System.Drawing.Size(820, 650)
$script:Form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$script:Form.MaximizeBox = $false

$title = New-Object System.Windows.Forms.Label
$title.Text = 'Gestor de copias de impresoras'
$title.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 18)
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(22, 18)
$script:Form.Controls.Add($title)

$subtitle = New-Object System.Windows.Forms.Label
$subtitle.Text = 'Guarda impresoras, puertos, preferencias principales y controladores para restaurarlos despues de reinstalar Windows.'
$subtitle.AutoSize = $false
$subtitle.Size = New-Object System.Drawing.Size(760, 38)
$subtitle.Location = New-Object System.Drawing.Point(25, 58)
$script:Form.Controls.Add($subtitle)

$group = New-Object System.Windows.Forms.GroupBox
$group.Text = 'Copias disponibles'
$group.Location = New-Object System.Drawing.Point(22, 100)
$group.Size = New-Object System.Drawing.Size(760, 190)
$script:Form.Controls.Add($group)

$script:LstBackups = New-Object System.Windows.Forms.ListBox
$script:LstBackups.Location = New-Object System.Drawing.Point(15, 28)
$script:LstBackups.Size = New-Object System.Drawing.Size(510, 140)
$script:LstBackups.HorizontalScrollbar = $true
$group.Controls.Add($script:LstBackups)

$script:BtnRestore = New-Object System.Windows.Forms.Button
$script:BtnRestore.Text = 'Restaurar seleccionada'
$script:BtnRestore.Location = New-Object System.Drawing.Point(540, 28)
$script:BtnRestore.Size = New-Object System.Drawing.Size(200, 36)
$group.Controls.Add($script:BtnRestore)

$script:BtnRestoreOther = New-Object System.Windows.Forms.Button
$script:BtnRestoreOther.Text = 'Restaurar otra carpeta...'
$script:BtnRestoreOther.Location = New-Object System.Drawing.Point(540, 72)
$script:BtnRestoreOther.Size = New-Object System.Drawing.Size(200, 36)
$group.Controls.Add($script:BtnRestoreOther)

$script:BtnOpen = New-Object System.Windows.Forms.Button
$script:BtnOpen.Text = 'Abrir carpeta de copias'
$script:BtnOpen.Location = New-Object System.Drawing.Point(540, 116)
$script:BtnOpen.Size = New-Object System.Drawing.Size(200, 30)
$group.Controls.Add($script:BtnOpen)

$script:BtnRefresh = New-Object System.Windows.Forms.Button
$script:BtnRefresh.Text = 'Actualizar lista'
$script:BtnRefresh.Location = New-Object System.Drawing.Point(540, 151)
$script:BtnRefresh.Size = New-Object System.Drawing.Size(200, 27)
$group.Controls.Add($script:BtnRefresh)

$script:BtnBackup = New-Object System.Windows.Forms.Button
$script:BtnBackup.Text = 'CREAR COPIA AHORA'
$script:BtnBackup.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 11)
$script:BtnBackup.Location = New-Object System.Drawing.Point(22, 307)
$script:BtnBackup.Size = New-Object System.Drawing.Size(300, 48)
$script:Form.Controls.Add($script:BtnBackup)

$script:ChkDrivers = New-Object System.Windows.Forms.CheckBox
$script:ChkDrivers.Text = 'Guardar tambien controladores de terceros (recomendado; puede ocupar bastante espacio)'
$script:ChkDrivers.Checked = $true
$script:ChkDrivers.AutoSize = $true
$script:ChkDrivers.Location = New-Object System.Drawing.Point(340, 323)
$script:Form.Controls.Add($script:ChkDrivers)

$logLabel = New-Object System.Windows.Forms.Label
$logLabel.Text = 'Registro de la operacion'
$logLabel.AutoSize = $true
$logLabel.Location = New-Object System.Drawing.Point(22, 374)
$script:Form.Controls.Add($logLabel)

$script:TxtLog = New-Object System.Windows.Forms.TextBox
$script:TxtLog.Location = New-Object System.Drawing.Point(22, 397)
$script:TxtLog.Size = New-Object System.Drawing.Size(760, 160)
$script:TxtLog.Multiline = $true
$script:TxtLog.ScrollBars = 'Vertical'
$script:TxtLog.ReadOnly = $true
$script:TxtLog.BackColor = [System.Drawing.Color]::White
$script:Form.Controls.Add($script:TxtLog)

$script:Progress = New-Object System.Windows.Forms.ProgressBar
$script:Progress.Location = New-Object System.Drawing.Point(22, 570)
$script:Progress.Size = New-Object System.Drawing.Size(760, 18)
$script:Form.Controls.Add($script:Progress)

$footer = New-Object System.Windows.Forms.Label
$footer.Text = "Version $($script:ProgramVersion) - Ejecute siempre como administrador y conserve toda esta carpeta en un USB."
$footer.AutoSize = $true
$footer.ForeColor = [System.Drawing.Color]::DimGray
$footer.Location = New-Object System.Drawing.Point(22, 593)
$script:Form.Controls.Add($footer)

$script:BtnRefresh.Add_Click({ Refresh-BackupList })

$script:BtnOpen.Add_Click({
    Start-Process explorer.exe -ArgumentList ('"{0}"' -f $script:BackupRoot)
})

$script:BtnBackup.Add_Click({
    Set-UiBusy $true
    $script:TxtLog.Clear()
    try {
        $backupFolder = New-PrinterBackup
        [System.Windows.Forms.MessageBox]::Show(
            "Copia terminada.`r`n`r`nCarpeta: $backupFolder`r`n`r`nCopie TODA la carpeta del programa a un disco USB antes de formatear.",
            'Copia creada',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "No se pudo completar la copia:`r`n$($_.Exception.Message)`r`n`r`nRevise el registro mostrado.",
            'Error al crear la copia',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
    finally {
        Set-UiBusy $false
    }
})

$script:BtnRestore.Add_Click({
    if (-not $script:LstBackups.SelectedItem) {
        [System.Windows.Forms.MessageBox]::Show('Seleccione primero una copia de la lista.', 'Seleccion necesaria') | Out-Null
        return
    }

    $selectedText = [string]$script:LstBackups.SelectedItem
    $backupFolder = $script:BackupMap[$selectedText]
    $confirmation = [System.Windows.Forms.MessageBox]::Show(
        "Se restauraran las impresoras guardadas en:`r`n$backupFolder`r`n`r`nNo se borraran las impresoras que ya existan. Desea continuar?",
        'Confirmar restauracion',
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )
    if ($confirmation -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    Set-UiBusy $true
    $script:TxtLog.Clear()
    try {
        [void](Restore-PrinterBackup -BackupFolder $backupFolder)
        [System.Windows.Forms.MessageBox]::Show(
            'Restauracion terminada. Reinicie el ordenador, conecte las impresoras USB y haga una pagina de prueba en cada impresora.',
            'Restauracion terminada',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "La restauracion no pudo completarse totalmente:`r`n$($_.Exception.Message)`r`n`r`nRevise el registro mostrado.",
            'Error de restauracion',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
    finally {
        Set-UiBusy $false
    }
})

$script:BtnRestoreOther.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Seleccione la carpeta de una copia (la que contiene Manifiesto.json o Impresoras.printerExport)'
    $dialog.ShowNewFolderButton = $false

    if ($dialog.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $backupFolder = $dialog.SelectedPath

    $confirmation = [System.Windows.Forms.MessageBox]::Show(
        "Se intentara restaurar la copia situada en:`r`n$backupFolder`r`n`r`nDesea continuar?",
        'Confirmar restauracion',
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Question
    )
    if ($confirmation -ne [System.Windows.Forms.DialogResult]::Yes) { return }

    Set-UiBusy $true
    $script:TxtLog.Clear()
    try {
        [void](Restore-PrinterBackup -BackupFolder $backupFolder)
        [System.Windows.Forms.MessageBox]::Show(
            'Restauracion terminada. Reinicie el ordenador y compruebe cada impresora.',
            'Restauracion terminada',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Information
        ) | Out-Null
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "La restauracion no pudo completarse totalmente:`r`n$($_.Exception.Message)",
            'Error de restauracion',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
    finally {
        Set-UiBusy $false
    }
})

Refresh-BackupList
Write-Log 'Programa preparado. Cree la copia antes de formatear y conserve toda la carpeta.'
[void]$script:Form.ShowDialog()
