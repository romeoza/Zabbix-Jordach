function Connect-ZXInstance {
    [CmdletBinding(DefaultParameterSetName = 'Credential')]
    [Alias("Connect-ZXServer")]
    param (
        [Parameter(Mandatory = $true)]
        [string]$Uri,

        [Parameter(Mandatory = $true, ParameterSetName = 'Credential')]
        [string]$Username,

        [Parameter(Mandatory = $true, ParameterSetName = 'Credential')]
        [string]$Password,

        # Pre-existing API token (Zabbix 5.4+ API tokens or a saved session token).
        [Parameter(Mandatory = $true, ParameterSetName = 'Token')]
        [string]$AuthToken,

        [string]$TokenId = (New-Guid).Guid
    )
    if ($PSCmdlet.ParameterSetName -eq 'Token') {
        return [ZabbixSession]::new($Uri, $AuthToken, $TokenId)
    }
    return [ZabbixSession]::new($Uri, $Username, $Password, $TokenId)
}
