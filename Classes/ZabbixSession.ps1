class ZabbixSession {

    # ── Properties ────────────────────────────────────────────────────────────
    [string] $Uri
    [string] $Token
    [string] $TokenId

    # Extra args splatted into every Invoke-RestMethod call (populated in constructor).
    hidden [hashtable] $_restArgs

    # ── Constructor ───────────────────────────────────────────────────────────
    ZabbixSession([string]$Uri, [string]$Username, [string]$Password, [string]$TokenId) {
        $this.Uri      = $Uri
        $this.TokenId  = $TokenId

        # SSL bypass: PS7+ supports -SkipCertificateCheck; PS5 needs ServicePointManager.
        if ([System.Environment]::Version.Major -ne 4) {
            $this._restArgs = @{ SkipCertificateCheck = $true }
        } else {
            $this._restArgs = @{}
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
        }

        $loginReq = [PSCustomObject]@{
            jsonrpc = '2.0'
            method  = 'user.login'
            params  = @{ username = $Username; password = $Password }
            id      = $TokenId
        }
        $body     = $loginReq | ConvertTo-Json -Depth 10 -Compress
        $restArgs = $this._restArgs
        $res      = Invoke-RestMethod $Uri -Method 'POST' -Headers $this._NewHeaders() -Body $body @restArgs
        if ($res.result) {
            $this.Token = $res.result
        } else {
            throw $res.error.message
        }
    }

    # Second constructor: accepts a pre-existing API token (Zabbix 5.4+ API tokens).
    ZabbixSession([string]$Uri, [string]$Token, [string]$TokenId) {
        $this.Uri     = $Uri
        $this.Token   = $Token
        $this.TokenId = $TokenId

        if ([System.Environment]::Version.Major -ne 4) {
            $this._restArgs = @{ SkipCertificateCheck = $true }
        } else {
            $this._restArgs = @{}
            [System.Net.ServicePointManager]::ServerCertificateValidationCallback = { $true }
        }
    }

    # ── Hidden helpers ─────────────────────────────────────────────────────────

    hidden [System.Collections.Generic.Dictionary[string, string]] _NewHeaders() {
        $h = New-Object "System.Collections.Generic.Dictionary[[String],[String]]"
        $h.Add("Content-Type", "application/json")
        return $h
    }

    # Builds a JSON-RPC body for a hashtable-params request (all authenticated calls).
    hidden [string] _BuildBody([string]$Method, [hashtable]$Params) {
        $req = [PSCustomObject]@{
            jsonrpc = '2.0'
            method  = $Method
            params  = $Params
            auth    = $this.Token
            id      = $this.TokenId
        }
        return $req | ConvertTo-Json -Depth 10 -Compress
    }

    # Builds a JSON-RPC body where params is a plain array (used by host.delete).
    hidden [string] _BuildBodyArray([string]$Method, [string[]]$Params) {
        $req = [PSCustomObject]@{
            jsonrpc = '2.0'
            method  = $Method
            params  = $Params
            auth    = $this.Token
            id      = $this.TokenId
        }
        return $req | ConvertTo-Json -Depth 10 -Compress
    }

    # Executes a single API call and returns the result payload.
    hidden [object] _Invoke([string]$Method, [hashtable]$Params) {
        $body     = $this._BuildBody($Method, $Params)
        $restArgs = $this._restArgs
        $res      = Invoke-RestMethod $this.Uri -Method 'POST' -Headers $this._NewHeaders() -Body $body @restArgs
        if ($res.error) { throw $res.error.message }
        return $res.result
    }

    # Executes chunked API calls when $Ids may exceed the API page limit.
    # $BaseParams  – params shared across all chunks (output, filters, etc.)
    # $Ids         – the full list of IDs to fan out
    # $IdKey       – the param name that receives the ID slice (e.g. 'hostids')
    # $ChunkSize   – max IDs per request
    hidden [object[]] _InvokeChunked([string]$Method, [hashtable]$BaseParams, [string[]]$Ids, [string]$IdKey, [int]$ChunkSize) {
        if (-not $Ids -or $Ids.Count -eq 0) { return @() }

        $results = [System.Collections.ArrayList]::new()

        $cloneParams = {
            param($src)
            $copy = @{}
            foreach ($k in $src.Keys) { $copy[$k] = $src[$k] }
            return $copy
        }

        if ($Ids.Count -gt $ChunkSize) {
            $totalRuns = [Math]::Ceiling($Ids.Count / $ChunkSize)
            $remainder = $Ids.Count % $ChunkSize
            $start = 0
            $end   = $ChunkSize - 1

            foreach ($i in 1..$totalRuns) {
                Write-Verbose "Chunk $i/$totalRuns – items $start to $end"
                $p          = & $cloneParams $BaseParams
                $p[$IdKey]  = @($Ids[$start..$end])
                $batch      = @($this._Invoke($Method, $p))
                if ($batch.Count -gt 0) { $results.AddRange($batch) | Out-Null }

                $start += $ChunkSize
                $end    = if ($end + $ChunkSize + 1 -gt $Ids.Count) { $end + $remainder } else { $end + $ChunkSize }
            }
        } else {
            $p         = & $cloneParams $BaseParams
            $p[$IdKey] = @($Ids)
            $batch     = @($this._Invoke($Method, $p))
            if ($batch.Count -gt 0) { $results.AddRange($batch) | Out-Null }
        }

        return $results.ToArray()
    }

    # ── Host operations ────────────────────────────────────────────────────────

    # GetHosts() – retrieve hosts. Optional $Options keys:
    #   HostId, Name, GroupId, TemplateID        – filter criteria
    #   ShowInventory, ShowGroups, ShowTemplates,
    #   ShowTriggers                              – include sub-object data
    #   InventoryItemProperty                    – override inventory field list
    #   ChunkSize (default 500)
    [object[]] GetHosts([hashtable]$Options) {
        # Step 1 – lightweight ID query respecting all filters
        $idParams = @{ output = @('hostid') }
        if ($Options.GroupId)    { $idParams.groupids    = $Options.GroupId }
        if ($Options.HostId)     { $idParams.hostids     = $Options.HostId }
        if ($Options.TemplateID) { $idParams.templateids = $Options.TemplateID }
        if ($Options.Name)       { $idParams.filter      = @{ host = $Options.Name } }

        $hids = @($this._Invoke('host.get', $idParams))
        Write-Verbose "Total hosts matched: $($hids.Count)"
        if ($hids.Count -eq 0) { return @() }

        # Step 2 – fetch full details in chunks
        $chunkSize = if ($Options.ChunkSize) { [int]$Options.ChunkSize } else { 500 }

        $detailParams = @{
            output = @('host','name','proxyid','proxy_groupid','assigned_proxyid',
                       'tls_connect','tls_accept','monitored_by','active_available','extend')
        }

        if ($Options.ShowInventory) {
            $invFields = if ($Options.InventoryItemProperty) {
                $Options.InventoryItemProperty
            } else {
                @('alias','asset_tag','chassis','contact','contract_number',
                  'date_hw_decommission','date_hw_expiry','date_hw_install','date_hw_purchase',
                  'deployment_status','hardware','hardware_full','host_netmask','host_networks',
                  'host_router','hw_arch','installer_name','location','location_lat','location_lon',
                  'macaddress_a','macaddress_b','model','name','notes','oob_ip','oob_netmask',
                  'oob_router','os','os_full','os_short','poc_1_cell','poc_1_email','poc_1_name',
                  'poc_1_notes','poc_1_phone_a','poc_1_phone_b','poc_1_screen','poc_2_cell',
                  'poc_2_email','poc_2_name','poc_2_notes','poc_2_phone_a','poc_2_phone_b',
                  'poc_2_screen','serialno_a','serialno_b','site_address_a','site_address_b',
                  'site_address_c','site_city','site_country','site_notes','site_rack',
                  'site_state','site_zip','software','software_app_a','software_app_b',
                  'software_app_c','software_app_d','software_app_e','software_full',
                  'tag','type','type_full','url_a','url_b','url_c','vendor')
            }
            $detailParams.selectInventory = $invFields
        }
        if ($Options.ShowGroups)    { $detailParams.selectGroups          = @('groupid','name') }
        if ($Options.ShowTemplates) { $detailParams.selectParentTemplates = @('templateid','name') }
        if ($Options.ShowTriggers)  { $detailParams.selectTriggers        = @('triggerid','description') }

        return $this._InvokeChunked('host.get', $detailParams, @($hids.hostid), 'hostids', $chunkSize)
    }

    [object[]] GetHosts() { return $this.GetHosts(@{}) }

    # ── Item operations ────────────────────────────────────────────────────────

    # Internal item query used by GetItems.
    hidden [object[]] _GetInternalItems([string[]]$HostIds, [string[]]$Key, [string[]]$Name) {
        $params = @{
            output  = @('hostid','host','lastclock','key_','name','lastvalue')
            hostids = $HostIds
        }
        if ($Key -or $Name) { $params.filter = @{} }
        if ($Name)          { $params.filter.name  = $Name }
        elseif ($Key)       { $params.filter['key_'] = $Key }
        return @($this._Invoke('item.get', $params))
    }

    # GetItems() – retrieve items. Optional $Options keys:
    #   HostId, HostName, GroupId, GroupName – scope (mutually exclusive; all hosts if omitted)
    #   Key, Name                            – item filter (one required)
    #   ChunkSize (default 500)
    [object[]] GetItems([hashtable]$Options) {
        $chunkSize = if ($Options.ChunkSize) { [int]$Options.ChunkSize } else { 500 }

        [object[]]$hostObjs = if ($Options.HostId) {
            $this.GetHosts(@{ HostId    = $Options.HostId;    ChunkSize = $chunkSize })
        } elseif ($Options.HostName) {
            $this.GetHosts(@{ Name      = $Options.HostName;  ChunkSize = $chunkSize })
        } elseif ($Options.GroupId) {
            $this.GetHosts(@{ GroupId   = $Options.GroupId;   ChunkSize = $chunkSize })
        } elseif ($Options.GroupName) {
            $gid = $this.GetGroups(@{ Group = $Options.GroupName })
            $this.GetHosts(@{ GroupId = @($gid.groupid); ChunkSize = $chunkSize })
        } else {
            $this.GetHosts(@{ ChunkSize = $chunkSize })
        }

        if (-not $hostObjs -or $hostObjs.Count -eq 0) { return @() }

        $hostHash = $hostObjs | Group-Object -Property hostid -AsHashTable -AsString
        $hostIds  = @($hostObjs.hostid)
        Write-Verbose "Total hosts for item query: $($hostIds.Count)"

        $results = [System.Collections.ArrayList]::new()

        if ($hostIds.Count -gt $chunkSize) {
            $totalRuns = [Math]::Ceiling($hostIds.Count / $chunkSize)
            $remainder = $hostIds.Count % $chunkSize
            $start = 0
            $end   = $chunkSize - 1

            foreach ($i in 1..$totalRuns) {
                Write-Verbose "Item chunk $i/$totalRuns – hosts $start to $end"
                $batch = $this._GetInternalItems($hostIds[$start..$end], $Options.Key, $Options.Name)
                $batch | ForEach-Object {
                    $_ | Add-Member -MemberType NoteProperty -Name 'Host' -Value $hostHash[$_.hostid].host -Force
                }
                if ($batch.Count -gt 0) { $results.AddRange($batch) | Out-Null }

                $start += $chunkSize
                $end    = if ($end + $chunkSize + 1 -gt $hostIds.Count) { $end + $remainder } else { $end + $chunkSize }
            }
        } else {
            $batch = $this._GetInternalItems($hostIds, $Options.Key, $Options.Name)
            $batch | ForEach-Object {
                $_ | Add-Member -MemberType NoteProperty -Name 'Host' -Value $hostHash[$_.hostid].host -Force
            }
            if ($batch.Count -gt 0) { $results.AddRange($batch) | Out-Null }
        }

        return $results.ToArray()
    }

    # ── Problem / event operations ─────────────────────────────────────────────

    # GetActiveProblems() – active alerts. Optional $Options keys:
    #   GroupId, HostId, Name  – filter criteria
    #   ChunkSize (default 500) – records per paged request; module loops silently
    [object[]] GetActiveProblems([hashtable]$Options) {
        $chunkSize = if ($Options.ChunkSize) { [int]$Options.ChunkSize } else { 500 }

        $pageParams = @{
            output             = 'extend'
            selectAcknowledges = @('userid','message')
            sortfield          = 'eventid'
            sortorder          = 'ASC'
            limit              = $chunkSize
        }
        if ($Options.GroupId) { $pageParams.groupids = $Options.GroupId }
        if ($Options.HostId)  { $pageParams.hostids  = $Options.HostId }
        if ($Options.Name)    { $pageParams.search   = @{ name = $Options.Name } }

        $allProblems = [System.Collections.ArrayList]::new()
        $lastEventId = $null
        do {
            if ($lastEventId) { $pageParams.eventid_from = [string]([long]$lastEventId + 1) }
            $page = @($this._Invoke('problem.get', $pageParams))

            if ($page.Count -gt 0) {
                $lastEventId = $page[-1].eventid

                # Enrich this page with host info via trigger lookup (chunked)
                $triggers  = @($this._InvokeChunked('trigger.get',
                    @{ selectHosts = @('hostid','host') },
                    @($page.objectid | Select-Object -Unique),
                    'triggerids', $chunkSize))
                $triggerHT = $triggers | Group-Object -Property triggerid -AsHashTable -AsString

                foreach ($p in $page) {
                    $p | Add-Member -MemberType NoteProperty -Name hostid -Value ($triggerHT[$p.objectid].hosts.hostid) -Force
                    $p | Add-Member -MemberType NoteProperty -Name host   -Value ($triggerHT[$p.objectid].hosts.host)   -Force
                }
                $allProblems.AddRange($page) | Out-Null
            }

            Write-Verbose "GetActiveProblems: cursor=$lastEventId, page=$($page.Count), total=$($allProblems.Count)"
        } while ($page.Count -eq $chunkSize)

        return $allProblems.ToArray()
    }

    [object[]] GetActiveProblems() { return $this.GetActiveProblems(@{}) }

    # GetHistoricalProblems() – historical events. Optional $Options keys:
    #   GroupId, HostId, Name, FromTimestamp, TillTimestamp – filter criteria
    #   ChunkSize (default 500) – records per paged request; module loops silently
    [object[]] GetHistoricalProblems([hashtable]$Options) {
        $chunkSize = if ($Options.ChunkSize) { [int]$Options.ChunkSize } else { 500 }

        $pageParams = @{
            output      = 'extend'
            selectHosts = @('hostid','host')
            sortfield   = 'eventid'
            sortorder   = 'ASC'
            limit       = $chunkSize
        }
        if ($Options.HostId)        { $pageParams.hostids   = $Options.HostId }
        if ($Options.GroupId)       { $pageParams.groupids  = $Options.GroupId }
        if ($Options.Name)          { $pageParams.search    = @{ name = $Options.Name } }
        if ($Options.FromTimestamp) { $pageParams.time_from = $Options.FromTimestamp }
        if ($Options.TillTimestamp) { $pageParams.time_till = $Options.TillTimestamp }

        $allEvents = [System.Collections.ArrayList]::new()
        $lastEventId = $null
        do {
            if ($lastEventId) { $pageParams.eventid_from = [string]([long]$lastEventId + 1) }
            $page = @($this._Invoke('event.get', $pageParams))
            if ($page.Count -gt 0) {
                $lastEventId = $page[-1].eventid
                $allEvents.AddRange($page) | Out-Null
            }
            Write-Verbose "GetHistoricalProblems: cursor=$lastEventId, page=$($page.Count), total=$($allEvents.Count)"
        } while ($page.Count -eq $chunkSize)

        return $allEvents.ToArray()
    }

    [object[]] GetHistoricalProblems() { return $this.GetHistoricalProblems(@{}) }

    # ── History / trend operations ─────────────────────────────────────────────

    # GetHistory() – required $Options keys: ItemId (string[]), ItemType (string)
    #   ItemType values: 'Numeric Float','Character','Log','Numeric Unsigned','Text'
    #   Optional: UnixTimeFrom, UnixTimeTill, ChunkSize (default 10)
    [object[]] GetHistory([hashtable]$Options) {
        $typeMap = @{
            'Numeric Float'    = 0
            'Character'        = 1
            'Log'              = 2
            'Numeric Unsigned' = 3
            'Text'             = 4
        }
        $params = @{ history = $typeMap[$Options.ItemType]; output = 'extend' }
        if ($Options.UnixTimeFrom) { $params.time_from = $Options.UnixTimeFrom }
        if ($Options.UnixTimeTill) { $params.time_till = $Options.UnixTimeTill }
        $chunkSize = if ($Options.ChunkSize) { [int]$Options.ChunkSize } else { 10 }
        return $this._InvokeChunked('history.get', $params, @($Options.ItemId), 'itemids', $chunkSize)
    }

    # GetTrend() – required $Options key: ItemId (string[])
    #   Optional: UnixTimeFrom, UnixTimeTill, ChunkSize (default 10)
    [object[]] GetTrend([hashtable]$Options) {
        $params = @{ output = 'extend' }
        if ($Options.UnixTimeFrom) { $params.time_from = $Options.UnixTimeFrom }
        if ($Options.UnixTimeTill) { $params.time_till = $Options.UnixTimeTill }
        $chunkSize = if ($Options.ChunkSize) { [int]$Options.ChunkSize } else { 10 }
        return $this._InvokeChunked('trend.get', $params, @($Options.ItemId), 'itemids', $chunkSize)
    }

    # ── Group / template / proxy operations ───────────────────────────────────

    # GetGroups() – Optional $Options key: Group (string[] – filter by name)
    [object[]] GetGroups([hashtable]$Options) {
        $params = @{}
        if ($Options.Group) { $params.filter = @{ name = $Options.Group } }
        return @($this._Invoke('hostgroup.get', $params))
    }

    [object[]] GetGroups() { return $this.GetGroups(@{}) }

    # GetTemplates() – Optional $Options key: Template (string[] – filter by name)
    [object[]] GetTemplates([hashtable]$Options) {
        $params = @{ output = @('templateid','name','description') }
        if ($Options.Template) { $params.filter = @{ host = $Options.Template } }
        return @($this._Invoke('template.get', $params))
    }

    [object[]] GetTemplates() { return $this.GetTemplates(@{}) }

    # GetProxies() – Optional $Options keys: Name (string), ProxyID (int[])
    [object[]] GetProxies([hashtable]$Options) {
        $params = @{ output = 'extend' }
        if ($Options.Name)    { $params.search   = @{ host = $Options.Name } }
        if ($Options.ProxyID) { $params.proxyids = $Options.ProxyID }
        return @($this._Invoke('proxy.get', $params))
    }

    [object[]] GetProxies() { return $this.GetProxies(@{}) }

    # ── Bulk host modification ─────────────────────────────────────────────────

    # AddHostToGroupAndTemplate() – mass-add hosts to groups and/or templates.
    [object] AddHostToGroupAndTemplate([string[]]$HostIds, [string[]]$GroupIds, [string[]]$TemplateIds) {
        $params = @{ hosts = @() }
        foreach ($h in $HostIds)     { $params.hosts     += @{ hostid     = $h } }
        if ($GroupIds) {
            $params.groups = @()
            foreach ($g in $GroupIds)    { $params.groups    += @{ groupid    = $g } }
        }
        if ($TemplateIds) {
            $params.templates = @()
            foreach ($t in $TemplateIds) { $params.templates += @{ templateid = $t } }
        }
        return $this._Invoke('host.massadd', $params)
    }

    # ClearHostGroupsAndTemplates() – mass-remove hosts from groups and/or templates.
    [object] ClearHostGroupsAndTemplates([string[]]$HostIds, [string[]]$GroupIds, [string[]]$TemplateIds) {
        $params = @{ hostids = $HostIds }
        if ($GroupIds)    { $params.groupids          = $GroupIds }
        if ($TemplateIds) { $params.templateids_clear = $TemplateIds }
        return $this._Invoke('host.massremove', $params)
    }

    # ── Single host operations ─────────────────────────────────────────────────

    # UpdateHost() – update host settings. $Options keys:
    #   Disable (bool), ProxyID (string), ProxyGroupID (string),
    #   TLSAccept (1/2/3/4/6), TLSConnect (1/2/4),
    #   DisableEncryption (bool), PskID (string), PskKey (string)
    [object] UpdateHost([string]$HostId, [hashtable]$Options) {
        $params = @{ output = 'extend'; hostid = $HostId }
        if ($Options.Disable)           { $params.status        = 1 }
        if ($Options.ProxyID)           { $params.proxy_hostid  = $Options.ProxyID;      $params.monitored_by = 1 }
        if ($Options.ProxyGroupID)      { $params.proxy_groupid = $Options.ProxyGroupID; $params.monitored_by = 2 }
        if ($Options.TLSAccept)         { $params.tls_accept    = $Options.TLSAccept }
        if ($Options.TLSConnect)        { $params.tls_connect   = $Options.TLSConnect }
        if ($Options.DisableEncryption) { $params.tls_accept    = 1; $params.tls_connect = 1 }
        if ($Options.PskID -and $Options.PskKey) {
            $params.tls_accept       = 2
            $params.tls_connect      = 2
            $params.tls_psk_identity = $Options.PskID
            $params.tls_psk          = $Options.PskKey
        }
        return $this._Invoke('host.update', $params)
    }

    # RemoveHost() – delete one or more hosts by ID.
    [object] RemoveHost([string[]]$HostIds) {
        $body     = $this._BuildBodyArray('host.delete', $HostIds)
        $restArgs = $this._restArgs
        $res      = Invoke-RestMethod $this.Uri -Method 'POST' -Headers $this._NewHeaders() -Body $body @restArgs
        if ($res.result) { return $res.result }
        throw $res.error
    }

    # ── Session lifecycle ──────────────────────────────────────────────────────

    [void] Disconnect() {
        try { $this._Invoke('user.logout', @{}) } catch {}
        $this.Token = $null
    }
}

# Connect-ZXInstance is defined here (same compilation unit as ZabbixSession) so
# that [ZabbixSession]::new() is resolvable in both PS 5.1 and PS 7.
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
