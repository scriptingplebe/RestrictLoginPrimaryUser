# Restrict Allow Log On Locally

A PowerShell-based endpoint security automation solution that dynamically restricts the Windows **Allow log on locally** user right using the primary user associated with an Intune-managed device.

The solution combines a local PowerShell client with an Azure Function backend. The endpoint authenticates to the Function using a device-specific client certificate, while the Function validates the certificate and retrieves the device's primary user through Microsoft Graph.

The endpoint then resolves the primary user's Microsoft Entra ID identity to a Windows SID and configures the local security policy using `secedit.exe`.

## Architecture

The solution consists of two components.

### 1. Endpoint Client

Runs locally on the Windows endpoint, typically through Microsoft Intune or another endpoint management platform.

Responsibilities:

- Retrieves the device's Microsoft Entra ID device ID using `dsregcmd`.
- Locates the device-specific client certificate in `LocalMachine\My`.
- Authenticates to the Azure Function using mutual TLS.
- Sends the Entra device ID to the Function.
- Receives the Intune primary user's UPN.
- Resolves the user's UPN to a Windows Security Identifier (SID).
- Exports the current local security policy.
- Configures the `SeInteractiveLogonRight` assignment.
- Applies the updated policy using `secedit.exe`.

### 2. Azure Function

Acts as the backend API responsible for validating device identity and retrieving Intune primary-user information.

Responsibilities:

- Receives the client certificate through the `X-ARR-ClientCert` request header.
- Validates the certificate chain against a configured trusted root.
- Performs certificate revocation checking.
- Authenticates to Microsoft Graph using a managed identity.
- Locates the Intune-managed device using its Entra device ID.
- Retrieves the associated primary user.
- Returns the primary user's UPN to the requesting endpoint.

The Azure Function does not directly modify endpoint security policy. The local client is responsible for applying the policy after receiving the primary user information.

## Execution Flow

```text
Windows Endpoint
      |
      v
Retrieve Entra Device ID
      |
      v
Locate Device Client Certificate
      |
      v
Authenticate to Azure Function
      |
      | Mutual TLS
      v
Azure Function
      |
      v
Validate Client Certificate
      |
      v
Authenticate to Microsoft Graph
      |
      v
Find Intune Managed Device
      |
      v
Retrieve Primary User
      |
      v
Return Primary User UPN
      |
      v
Windows Endpoint
      |
      v
Resolve UPN to SID
      |
      v
Generate Updated Security Policy
      |
      v
Apply Policy Using secedit.exe
```

## Security Policy

The solution is designed to restrict interactive local sign-in to Administrators and the primary user associated with the device.

The intended `SeInteractiveLogonRight` assignment is:

| Account / Group | Allow log on locally |
|---|---|
| Administrators | Allowed |
| Intune Primary User | Allowed |
| Backup Operators | Not explicitly allowed |
| Guest | Not explicitly allowed |
| Users | Not explicitly allowed |

**Important:** The script replaces the existing assignment rather than appending to it. Any previously authorized accounts or groups not included in the new assignment lose their Allow log on locally permission.

The Windows **Deny log on locally** policy takes precedence over Allow log on locally.

Remote Desktop access is controlled separately through `SeRemoteInteractiveLogonRight`.

## Requirements

### Endpoint Requirements

- Windows 10 or Windows 11.
- Microsoft Entra ID-joined device.
- Device enrolled in Microsoft Intune.
- PowerShell 5.1 or later.
- Local administrative privileges (or execution under SYSTEM).
- `secedit.exe` available.
- Network connectivity to the Azure Function endpoint.
- A valid device-specific client certificate.

### Device Certificate Requirements

The endpoint client authenticates using a certificate stored in:

`Cert:\LocalMachine\My`

The certificate must:

- Have an associated private key.
- Have a subject matching the Entra device ID (`CN=<DeviceId>`).
- Be issued by the configured issuing CA.
- Chain to the trusted root certificate configured in the Azure Function.
- Be valid and pass certificate revocation validation.
- Be suitable for client authentication.

The account executing the local script must have permission to access the certificate's private key.

The certificate selection logic should also be configured to identify the intended issuing CA rather than relying on an unrestricted certificate search.

### Azure Function Requirements

- Azure Function App using PowerShell.
- Windows-hosted Function App for the certificate-store implementation shown.
- HTTP-triggered Function.
- Managed identity enabled.
- Microsoft Graph PowerShell modules.
- Inbound client certificate authentication configured.
- Trusted root and issuing CA certificates available to the Function.
- Microsoft Graph application permissions.

## Certificate Configuration

The solution uses mutual TLS (mTLS) to authenticate endpoints to the Azure Function.

### Endpoint Certificate

The endpoint certificate is installed in the local machine certificate store:

`LocalMachine\My`

The local script identifies the certificate by matching its subject to the Entra device ID.

The certificate's private key is used when making the HTTP request:

```powershell
Invoke-RestMethod `
    -Uri $ProxyUrl `
    -Method Post `
    -Certificate $Cert `
    -ContentType "application/json" `
    -Body $Body
```

### Azure Function Certificates

The Function validates the incoming certificate using a custom certificate trust configuration.

Two certificates are required:

| Certificate | Purpose |
|---|---|
| Root CA | Establishes the trusted certificate chain |
| Issuing CA | Provides the intermediate certificate needed for chain building |

The Function retrieves these certificates from:

`Cert:\CurrentUser\My`

The corresponding thumbprints are configured through Function App settings.

**Required Application Settings:**

| Setting | Description |
|---|---|
| `ROOT_THUMBPRINT` | Thumbprint of the trusted root CA |
| `ISSUER_THUMBPRINT` | Thumbprint of the issuing/intermediate CA |
| `WEBSITE_LOAD_CERTIFICATES` | Specifies which certificates App Service should load into the application certificate store |

Example:

```text
ROOT_THUMBPRINT=<ROOT_CA_THUMBPRINT>
ISSUER_THUMBPRINT=<ISSUING_CA_THUMBPRINT>
WEBSITE_LOAD_CERTIFICATES=<ROOT_CA_THUMBPRINT>,<ISSUING_CA_THUMBPRINT>
```

Only the public CA certificates are needed by the Function for chain validation. The endpoint's private client certificate key must remain on the endpoint.

The Function uses online revocation checking, so outbound connectivity to the relevant certificate revocation infrastructure (CRL/OCSP) is also required.

## Azure Function Configuration

### 1. Enable Managed Identity

Enable a system-assigned or user-assigned managed identity on the Azure Function App.

The managed identity is used to authenticate to Microsoft Graph without storing application credentials or client secrets in the Function.

### 2. Microsoft Graph Permissions

Assign the following Microsoft Graph **Application Permission** to the Function's managed identity:

| Permission | Purpose |
|---|---|
| `DeviceManagementManagedDevices.Read.All` | Read Intune managed devices and their associated primary users |

Administrator consent must be granted.

The managed identity must be authorized to read Intune device information through Microsoft Graph.

### 3. PowerShell Modules

The Function requires the following Microsoft Graph modules:

```powershell
@{
    'Microsoft.Graph.Authentication' = '2.*'
    'Microsoft.Graph.DeviceManagement' = '2.*'
}
```

Place these dependencies in `requirements.psd1` at the root of the Function App.

The modules provide:

- `Connect-MgGraph`
- `Get-MgDeviceManagementManagedDevice`
- `Get-MgDeviceManagementManagedDeviceUser`

### 4. Managed Identity Authentication

The Function should establish its Microsoft Graph connection using its managed identity.

Example `profile.ps1`:

```powershell
Connect-MgGraph -Identity -NoWelcome
```

This allows the Function to authenticate to Microsoft Graph without embedding credentials in the application.

### 5. Managed Dependencies

For Azure Functions deployments using managed dependencies, enable the feature in `host.json`:

```json
{
    "version": "2.0",
    "managedDependency": {
        "enabled": true
    }
}
```

Ensure the selected hosting plan supports the chosen module deployment method.

### 6. Client Certificate Authentication

Enable HTTPS and configure inbound client certificate authentication for the Function App.

Recommended configuration:

- HTTPS Only: Enabled.
- Client Certificate Mode: Required.
- Client Certificate Validation: Performed by the Function code.

The Azure App Service infrastructure forwards the client certificate to the application through the `X-ARR-ClientCert` request header.

The Function performs its own certificate chain validation rather than relying solely on the presence of the header.

The hosting plan must support inbound client certificate authentication.

## API Request / Response

### Request

The endpoint sends the Entra device ID to the Function.

```json
{
    "DeviceId": "00000000-0000-0000-0000-000000000000"
}
```

The client certificate is transmitted separately through the TLS client authentication mechanism.

### Response

When the device is found and a primary user is associated with it, the Function returns:

```json
{
    "PrimaryUser": "user@domain.com"
}
```

The endpoint uses the returned UPN to resolve the Windows account to a SID.

## Deployment Considerations

### Endpoint Deployment

The local client can be deployed using Microsoft Intune or another endpoint management platform.

Recommended considerations:

- Run with sufficient local privileges to modify user rights assignments.
- Ensure the device certificate is installed before execution.
- Ensure the certificate private key is accessible to the execution context.
- Configure the Azure Function URL.
- Configure the expected certificate issuer.
- Validate the resolved primary user before applying the policy.

### Azure Deployment

The Azure Function should be deployed separately from the endpoint client.

Ensure:

- Managed identity is enabled.
- Microsoft Graph permissions have been granted.
- Required PowerShell modules are available.
- Root and issuing CA certificates are loaded.
- Certificate thumbprints are configured correctly.
- HTTPS and client certificate authentication are enabled.
- The Function can reach Microsoft Graph and the certificate revocation endpoints.

## Security Considerations

- Client certificates should be issued specifically for device authentication.
- Private keys must remain protected and should not be stored in source control.
- The Function should validate that the presented certificate belongs to the device ID supplied in the request.
- Invalid or missing certificates must result in an explicit HTTP 403 response.
- Certificate expiration and revocation should be accounted for.
- The Azure Function should use the least-privileged Graph permissions necessary.
- Local policy changes should be tested before broad deployment.
- Domain Group Policy and Intune security configurations may subsequently overwrite local user rights assignments.
- Maintain a recovery mechanism to prevent administrative lockout.

## Implementation Notes

The supplied implementation is a starting point for the complete workflow. Before production deployment, ensure the following safeguards are implemented:

1. Bind the certificate identity to the supplied `DeviceId`. Certificate chain validity alone does not establish that the caller owns the particular device ID in the request.
2. Explicitly return HTTP 403 when certificate validation fails, including when `X509Chain.Build()` returns `false` without throwing an exception.
3. Ensure the endpoint formats the returned UPN as `AzureAD\user@domain.com` when resolving the Windows account to a SID.
4. Ensure the Administrators group is represented by its SID (`S-1-5-32-544`) in the security policy INF file.
5. Replace any placeholder issuer filters with the actual issuing CA identification criteria.
6. Handle devices that do not have an Intune primary user assigned rather than attempting to apply an incomplete policy.

## Disclaimer

This solution modifies Windows local security policy and can impact the ability of users to sign in interactively.

Test in a controlled environment before deploying to production endpoints.

The Azure Function provides centralized identity lookup and certificate validation, while the endpoint remains responsible for applying the local security policy.
