param($Request, $TriggerMetadata)

# Grab cert from header
$base64Cert = $request.Headers["X-ARR-ClientCert"]

try {
    # Convert the Base64 string into a raw byte array
    $certBytes = [Convert]::FromBase64String($base64Cert)

    # Create a new cert
    $SCEPcert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($certBytes)

    $rootThumbprint = $env:ROOT_THUMBPRINT
    $issuerThumbprint = $env:ISSUER_THUMBPRINT

    $rootCert = Get-Item "Cert:\CurrentUser\My\$rootThumbprint"
    $issuerCert = Get-Item "Cert:\CurrentUser\My\$issuerThumbprint"

    # Create a new X509 chain for validation
    $chain = [System.Security.Cryptography.X509Certificates.X509Chain]::new()

    $chain.ChainPolicy.TrustMode = [System.Security.Cryptography.X509Certificates.X509ChainTrustMode]::CustomRootTrust

    $chain.ChainPolicy.CustomTrustStore.Add($rootCert)

    $chain.ChainPolicy.ExtraStore.Add($issuerCert)

    $chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::Online

    $isValid = $chain.Build($SCEPcert)
}
catch { 
    if (-not $isValid) {
        Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::Forbidden
            Headers = @{
                "Content-Type" = "application/json"
            }
            Body = @{
                Success = $false
                Error   = "Certificate validation failed."
            } | ConvertTo-Json -Compress
        })

        return
    }
}

$Body = $Request.Body

$DeviceId = $Body.DeviceId

if ($isValid) {

    try {
    [String]$IntuneId = (Get-MgDeviceManagementManagedDevice -Filter "azureAdDeviceId eq '$DeviceId'" | Select-Object -ExpandProperty Id)
    
    $PrimaryUser = Get-MgDeviceManagementManagedDeviceUser `
        -ManagedDeviceId $IntuneId `
        -All |
    Select-Object -First 1 -ExpandProperty UserPrincipalName

    Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
        StatusCode = [HttpStatusCode]::OK
        Body       = @{
            PrimaryUser = $PrimaryUser
        } | ConvertTo-Json -Compress
    })
    }
    catch {
        Push-OutputBinding -Name Response -Value ([HttpResponseContext]@{
            StatusCode = [HttpStatusCode]::InternalServerError
            Body       = @{
                Success = $false
                Error   = "An error occurred: $($_.Exception.Message)"
            } | ConvertTo-Json -Compress
        })
    }
}