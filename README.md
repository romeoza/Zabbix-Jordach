# Zabbix-Jordach

A PowerShell module for interacting with the Zabbix JSON-RPC API, designed for large environments where a single unscoped API call would return tens of thousands of records and cause server-side errors. All bulk operations are silently batched — you set a `ChunkSize` and the module handles pagination transparently.

## Requirements

| Requirement | Version |
|---|---|
| PowerShell | 5.1 or 7+ |
| Zabbix | 5.4 or later (tested against 7.0) |

SSL certificate validation is bypassed automatically (self-signed certificates are accepted). No external dependencies are required.

## Installation

Clone or copy the module folder, then import it:

```powershell
Import-Module .\Zabbix-Jordach.psd1
```

To access the `[ZabbixSession]` type by name in your scripts (e.g. for type annotations), use `using module` instead:

```powershell
using module .\Zabbix-Jordach.psd1
```

## Quick Start

```powershell
# Connect with username and password
$session = Connect-ZXInstance -Uri 'https://zabbix.corp/zabbix/api_jsonrpc.php' `
                               -Username 'Admin' `
                               -Password 'zabbix'

# Connect with a pre-existing API token (Zabbix 5.4+)
$session = Connect-ZXInstance -Uri 'https://zabbix.corp/zabbix/api_jsonrpc.php' `
                               -AuthToken 'abc123...'

# Use methods on the returned session object
$hosts = $session.GetHosts()
$session.Disconnect()
```

`Connect-ZXInstance` returns a `ZabbixSession` object. Every subsequent operation is a method call on that object — no credentials need to be passed again.

---

## Reference

### Connect-ZXInstance

Authenticates against the Zabbix API and returns a live `ZabbixSession` object.

```powershell
Connect-ZXInstance [-Uri] <string> [-Username] <string> [-Password] <string> [-TokenId <string>]
Connect-ZXInstance [-Uri] <string> [-AuthToken] <string> [-TokenId <string>]
```

| Parameter | Type | Description |
|---|---|---|
| `Uri` | string | Full URL to the Zabbix JSON-RPC endpoint (e.g. `https://host/zabbix/api_jsonrpc.php`) |
| `Username` | string | Zabbix username (credential set) |
| `Password` | string | Zabbix password (credential set) |
| `AuthToken` | string | Pre-existing API token (token set, Zabbix 5.4+) |
| `TokenId` | string | Optional request correlation ID. Defaults to a new GUID. |

Alias: `Connect-ZXServer`

---

### $session.GetHosts()

Retrieves hosts. Returns an array of host objects.

```powershell
$session.GetHosts()
$session.GetHosts(@{ <Options> })
```

**Options:**

| Key | Type | Description |
|---|---|---|
| `HostId` | string / string[] | Filter by one or more host IDs |
| `Name` | string | Filter by exact host technical name |
| `GroupId` | string / string[] | Filter by host group ID |
| `TemplateID` | string / string[] | Filter by linked template ID |
| `ShowInventory` | bool | Include inventory data in the result |
| `InventoryItemProperty` | string[] | Override the list of inventory fields returned (defaults to all fields) |
| `ShowGroups` | bool | Include `groups` (groupid, name) in the result |
| `ShowTemplates` | bool | Include `parentTemplates` (templateid, name) in the result |
| `ShowTriggers` | bool | Include `triggers` (triggerid, description) in the result |
| `ChunkSize` | int | Hosts per API request. Default: `500` |

**Examples:**

```powershell
# All hosts
$hosts = $session.GetHosts()

# Hosts in a specific group
$hosts = $session.GetHosts(@{ GroupId = '14' })

# One host by name, with inventory and group membership
$host = $session.GetHosts(@{ Name = 'WEBSERVER01'; ShowInventory = $true; ShowGroups = $true })

# Large environment — fetch in batches of 200
$hosts = $session.GetHosts(@{ GroupId = '14'; ChunkSize = 200 })
```

---

### $session.GetItems()

Retrieves items for one or more hosts. Returns an array of item objects, each enriched with a `Host` property containing the technical host name.

```powershell
$session.GetItems(@{ <Options> })
```

**Options** (scope — pick one):

| Key | Type | Description |
|---|---|---|
| `HostId` | string / string[] | Scope to specific host IDs |
| `HostName` | string | Scope to a host by technical name |
| `GroupId` | string / string[] | Scope to a host group ID |
| `GroupName` | string | Scope to a host group by name |

**Options** (filter — pick one):

| Key | Type | Description |
|---|---|---|
| `Key` | string / string[] | Filter by item key |
| `Name` | string / string[] | Filter by item display name |

**Options** (tuning):

| Key | Type | Description |
|---|---|---|
| `ChunkSize` | int | Hosts per item request batch. Default: `500` |

**Examples:**

```powershell
# All CPU items for a group
$items = $session.GetItems(@{ GroupId = '14'; Key = 'system.cpu.util' })

# Items by display name on a single host
$items = $session.GetItems(@{ HostName = 'WEBSERVER01'; Name = 'CPU utilization' })

# All items across a large group
$items = $session.GetItems(@{ GroupId = '14'; ChunkSize = 100 })
```

---

### $session.GetActiveProblems()

Retrieves currently active problems (unresolved triggers). Silently pages through the full result set using cursor-based pagination. Returns an array of problem objects, each enriched with `hostid` and `host` properties via a trigger lookup.

```powershell
$session.GetActiveProblems()
$session.GetActiveProblems(@{ <Options> })
```

**Options:**

| Key | Type | Description |
|---|---|---|
| `GroupId` | string / string[] | Scope to a host group |
| `HostId` | string / string[] | Scope to specific hosts |
| `Name` | string | Filter by problem name (substring search) |
| `ChunkSize` | int | Records per API request page. Default: `500` |

> **Note:** On very large environments (10,000+ monitored hosts), an unscoped call will work but may take significant time because each page requires an additional trigger lookup to resolve host details. Scoping by `GroupId` or `HostId` is recommended for interactive use.

**Examples:**

```powershell
# Active problems in a group
$problems = $session.GetActiveProblems(@{ GroupId = '14' })

# Active problems on a single host
$problems = $session.GetActiveProblems(@{ HostId = '10084' })

# All active problems, smaller pages for memory-constrained environments
$problems = $session.GetActiveProblems(@{ ChunkSize = 100 })
```

---

### $session.GetHistoricalProblems()

Retrieves historical events (problems including resolved ones) from the Zabbix event log. Silently pages through the full result set using cursor-based pagination. Returns an array of event objects, each including a `hosts` sub-object with `hostid` and `host`.

```powershell
$session.GetHistoricalProblems()
$session.GetHistoricalProblems(@{ <Options> })
```

**Options:**

| Key | Type | Description |
|---|---|---|
| `GroupId` | string / string[] | Scope to a host group |
| `HostId` | string / string[] | Scope to specific hosts |
| `Name` | string | Filter by event name (substring search) |
| `FromTimestamp` | int (Unix) | Return events after this time |
| `TillTimestamp` | int (Unix) | Return events before this time |
| `ChunkSize` | int | Records per API request page. Default: `500` |

**Examples:**

```powershell
# Full event history for a host
$events = $session.GetHistoricalProblems(@{ HostId = '10084' })

# Last 7 days of events for a group
$from  = [DateTimeOffset]::UtcNow.AddDays(-7).ToUnixTimeSeconds()
$till  = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$events = $session.GetHistoricalProblems(@{
    GroupId       = '14'
    FromTimestamp = $from
    TillTimestamp = $till
})

# Small pages for a host with a large event history
$events = $session.GetHistoricalProblems(@{ HostId = '10084'; ChunkSize = 50 })
```

---

### $session.GetHistory()

Retrieves raw metric history for specific items. Returns an array of history records.

```powershell
$session.GetHistory(@{ <Options> })
```

**Required options:**

| Key | Type | Description |
|---|---|---|
| `ItemId` | string[] | One or more item IDs to retrieve history for |
| `ItemType` | string | Data type of the item (see table below) |

**Item type values:**

| Value | Zabbix type |
|---|---|
| `'Numeric Float'` | Float (type 0) |
| `'Character'` | Character (type 1) |
| `'Log'` | Log (type 2) |
| `'Numeric Unsigned'` | Unsigned integer (type 3) |
| `'Text'` | Text (type 4) |

**Optional options:**

| Key | Type | Description |
|---|---|---|
| `UnixTimeFrom` | int | Start of the time range |
| `UnixTimeTill` | int | End of the time range |
| `ChunkSize` | int | Item IDs per request. Default: `10` |

**Example:**

```powershell
$from = ConvertTo-UnixTimeStamp (Get-Date).AddDays(-1)
$history = $session.GetHistory(@{
    ItemId       = @('28144', '28145')
    ItemType     = 'Numeric Float'
    UnixTimeFrom = $from
})
```

---

### $session.GetTrend()

Retrieves trend data (hourly min/max/avg aggregates) for specific items. Returns an array of trend records.

```powershell
$session.GetTrend(@{ <Options> })
```

**Required options:**

| Key | Type | Description |
|---|---|---|
| `ItemId` | string[] | One or more item IDs |

**Optional options:**

| Key | Type | Description |
|---|---|---|
| `UnixTimeFrom` | int | Start of the time range |
| `UnixTimeTill` | int | End of the time range |
| `ChunkSize` | int | Item IDs per request. Default: `10` |

**Example:**

```powershell
$trends = $session.GetTrend(@{
    ItemId       = @('28144')
    UnixTimeFrom = ConvertTo-UnixTimeStamp (Get-Date).AddDays(-30)
})
```

---

### $session.GetGroups()

Retrieves host groups. Returns an array of group objects (`groupid`, `name`).

```powershell
$session.GetGroups()
$session.GetGroups(@{ Group = 'Linux servers' })
$session.GetGroups(@{ Group = @('Linux servers', 'Windows servers') })
```

| Key | Type | Description |
|---|---|---|
| `Group` | string / string[] | Filter by exact group name(s) |

---

### $session.GetTemplates()

Retrieves templates. Returns an array of template objects (`templateid`, `name`, `description`).

```powershell
$session.GetTemplates()
$session.GetTemplates(@{ Template = 'Linux by Zabbix agent' })
```

| Key | Type | Description |
|---|---|---|
| `Template` | string / string[] | Filter by exact template host name(s) |

---

### $session.GetProxies()

Retrieves proxies. Returns an array of proxy objects.

```powershell
$session.GetProxies()
$session.GetProxies(@{ Name = 'proxy-eu-01' })
$session.GetProxies(@{ ProxyID = @(20, 21) })
```

| Key | Type | Description |
|---|---|---|
| `Name` | string | Filter by proxy name (substring search) |
| `ProxyID` | int[] | Filter by proxy IDs |

---

### $session.AddHostToGroupAndTemplate()

Mass-adds one or more hosts to host groups and/or templates.

```powershell
$session.AddHostToGroupAndTemplate(
    [string[]] $HostIds,
    [string[]] $GroupIds,
    [string[]] $TemplateIds
)
```

Pass `$null` for `$GroupIds` or `$TemplateIds` to skip that assignment.

**Example:**

```powershell
$session.AddHostToGroupAndTemplate(
    @('10084', '10085'),   # hosts
    @('16'),               # groups
    @('10001', '10002')    # templates
)
```

---

### $session.ClearHostGroupsAndTemplates()

Mass-removes hosts from host groups and/or unlinks templates (without clearing template items).

```powershell
$session.ClearHostGroupsAndTemplates(
    [string[]] $HostIds,
    [string[]] $GroupIds,
    [string[]] $TemplateIds
)
```

---

### $session.UpdateHost()

Updates settings on a single host.

```powershell
$session.UpdateHost([string] $HostId, [hashtable] $Options)
```

**Options:**

| Key | Type | Description |
|---|---|---|
| `Disable` | bool | Set host status to disabled |
| `ProxyID` | string | Assign a proxy by ID (sets `monitored_by = 1`) |
| `ProxyGroupID` | string | Assign a proxy group by ID (sets `monitored_by = 2`) |
| `TLSAccept` | int | Accepted connection types bitmask (1=unencrypted, 2=PSK, 4=cert) |
| `TLSConnect` | int | Outgoing connection type (1=unencrypted, 2=PSK, 4=cert) |
| `DisableEncryption` | bool | Force both `TLSAccept` and `TLSConnect` to unencrypted (1) |
| `PskID` | string | PSK identity string (requires `PskKey`) |
| `PskKey` | string | PSK secret (requires `PskID`; sets TLS to PSK mode) |

**Examples:**

```powershell
# Disable a host
$session.UpdateHost('10084', @{ Disable = $true })

# Reassign to a proxy
$session.UpdateHost('10084', @{ ProxyID = '20' })

# Configure PSK encryption
$session.UpdateHost('10084', @{ PskID = 'host001'; PskKey = 'abc123...' })
```

---

### $session.RemoveHost()

Permanently deletes one or more hosts by ID.

```powershell
$session.RemoveHost([string[]] $HostIds)
```

```powershell
$session.RemoveHost(@('10084', '10085'))
```

---

### $session.Disconnect()

Logs out the current session (invalidates the auth token on the server). Safe to call even if the token was pre-provided.

```powershell
$session.Disconnect()
```

---

### ConvertTo-UnixTimeStamp

Converts a `DateTime` to a Unix timestamp (seconds since epoch). Returns `0` if the date is in the future or before the epoch.

```powershell
$ts = ConvertTo-UnixTimeStamp (Get-Date).AddDays(-7)
```

---

### ConvertFrom-UnixTimeStamp

Converts a Unix timestamp (integer seconds) to a `DateTime`. Returns `0` if the timestamp is zero or negative.

```powershell
$date = ConvertFrom-UnixTimeStamp 1746662400
```

---

## Large Environment Notes

### How batching works

The module uses two pagination strategies depending on the API method:

**ID-based chunking** (`GetHosts`, `GetItems`, `GetHistory`, `GetTrend`): A lightweight query first retrieves all matching IDs, then detail fetches are fanned out across multiple requests capped at `ChunkSize` IDs each.

**Cursor-based paging** (`GetActiveProblems`, `GetHistoricalProblems`): Records are fetched in pages sorted by `eventid ASC`. Each subsequent page uses `eventid_from = lastEventId + 1` as the cursor. The loop stops when a page returns fewer records than `ChunkSize`. This avoids the `offset` parameter, which Zabbix 7.x does not support on these endpoints.

All looping is transparent — callers receive a single flat array.

### Choosing a ChunkSize

| Scenario | Recommended ChunkSize |
|---|---|
| Default (most environments) | `500` (default) |
| Server under load / memory pressure | `100–200` |
| Very slow WAN link to Zabbix | `50–100` |
| Fast LAN, large result sets | `1000` |

`GetHistory` and `GetTrend` default to `10` because history requests per item can return thousands of data points each.

---

## Module Structure

```
Zabbix-Jordach/
├── Classes/
│   └── ZabbixSession.ps1      # ZabbixSession class + Connect-ZXInstance function
├── Public/
│   ├── ConvertFrom-UnixTimeStamp.ps1
│   └── ConvertTo-UnixTimeStamp.ps1
├── Zabbix-Jordach.psm1
└── Zabbix-Jordach.psd1
```

Only three functions are exported: `Connect-ZXInstance`, `ConvertTo-UnixTimeStamp`, and `ConvertFrom-UnixTimeStamp`. All other operations are methods on the `ZabbixSession` object returned by `Connect-ZXInstance`.

`Connect-ZXInstance` is defined in `Classes/ZabbixSession.ps1` alongside the class (not in a separate `Public/` file). This is a PS 5.1 requirement: a function that calls `[ZabbixSession]::new()` must be in the same compilation unit as the class definition, otherwise the type cannot be resolved at call time.

---

## PS 5.1 Compatibility

The module is tested on Windows PowerShell 5.1 and PowerShell 7+. Two constraints apply to PS 5.1 that do not affect PS 7:

**UTF-8 BOM required on `ZabbixSession.ps1`.**  PS 5.1 uses the system ANSI codepage when no BOM is present, which corrupts the multi-byte Unicode sequences in comments and silently breaks the class parser. The file is saved with a UTF-8 BOM (`EF BB BF`). If you edit the file and save without a BOM, the class will fail to load on PS 5.1.

**Class and factory function must share a compilation unit.**  `Connect-ZXInstance` lives in `Classes/ZabbixSession.ps1` for this reason. Moving it to a separate file will cause `Unable to find type [ZabbixSession]` when called under PS 5.1, even though the module imports without error.

**`using module` vs `Import-Module`.**  On PS 5.1, `Import-Module` is sufficient for all method calls on the returned session object. `using module` is only needed if you want to reference `[ZabbixSession]` by name as a type in your own script (e.g. for parameter type annotations).

---

## License

MIT — see [LICENSE](LICENSE).

Original module by Jordach Singh. Some internal query patterns derived from [PoshZabbixTools](https://github.com/twwilliams/PoshZabbixTools) by Trent Willingham.
