$AzureAdDeviceId = (dsregcmd /status |
    Select-String "DeviceId\s+:" |
    Select-Object -First 1 |
    ForEach-Object { $_.ToString().Split(":")[1].Trim() })
Write-Host "Entra Device ID: $AzureAdDeviceId"

$Cert = Get-ChildItem Cert:\LocalMachine\My |
    Where-Object {
        $_.HasPrivateKey -and
        $_.Subject -eq "CN=$AzureAdDeviceId" -and
        $_.Issuer -like "#Input Name"
    } |
    Select-Object -First 1

# Azure Function URL
$ProxyUrl = # Enter Azure Function URL here

$Body = @{
    DeviceId     = $AzureAdDeviceId
} | ConvertTo-Json

# Send request to Azure Function with needed information and certificate for authentication
try {
    $Response = Invoke-RestMethod -Uri $ProxyUrl -Method "Post" -Certificate $Cert -ContentType "application/json" -Body $Body
} catch {
    Write-Error "Request failed: $($_.Exception.Message)"
    return
}

$Account = $Response.PrimaryUser

try {
    # Resolve account to SID
    $SID = ([System.Security.Principal.NTAccount]$Account).Translate(
    [System.Security.Principal.SecurityIdentifier]).Value

    Write-Host "Resolved $Account to $SID"

    # Temporary security policy files
    $TempPath = Join-Path $env:TEMP "LogOnLocally"
    
    New-Item -Path $TempPath -ItemType Directory -Force | Out-Null

    $ExportPath = Join-Path $TempPath "CurrentPolicy.inf"
    
    $DatabasePath = Join-Path $TempPath "SecurityPolicy.sdb"

    # Export existing local security policy
    secedit.exe /export /cfg $ExportPath /areas USER_RIGHTS | Out-Null

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to export security policy."
    }

    # Read policy
    $Policy = Get-Content $ExportPath -Raw

    # Find existing interactive logon assignment
    $Pattern = '(?m)^SeInteractiveLogonRight\s*=\s*(.*)$'
    $Match = [regex]::Match($Policy, $Pattern)

    if (-not $Match.Success) {
        throw "SeInteractiveLogonRight was not found."
    }

    $ExistingSIDs = @(
        $Match.Groups[1].Value -split ',' |
        ForEach-Object { $_.Trim().TrimStart('*') } |
        Where-Object { $_ }
    )

    # Avoid duplicate assignments
    if ($SID -in $ExistingSIDs) {
        Write-Host "$Account already has Allow log on locally."
        return
    }

    # Append new SID while preserving existing assignments
    $UpdatedSIDs = ( "Administrators" + $SID | Select-Object -Unique) |
        ForEach-Object { "*$_" }

    $UpdatedLine = "SeInteractiveLogonRight = " +
        ($UpdatedSIDs -join ',')
    

    $Policy = [regex]::Replace(
        $Policy,
        $Pattern,
        $UpdatedLine
    )

    Set-Content -Path $ExportPath -Value $Policy -Encoding Unicode

    # Apply updated security policy
    secedit.exe /configure /db $DatabasePath /cfg $ExportPath /areas USER_RIGHTS | Out-Null

    if ($LASTEXITCODE -ne 0) {
        throw "Failed to apply security policy."
    }

    Write-Host "Successfully assigned Allow log on locally to $Account"
}
catch {
    Write-Error $_
}
