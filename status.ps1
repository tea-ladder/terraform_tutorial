param([string]$State)
# Copilot hooks から呼ばれ、状態を記録して index.html を作り直す
try {
    $reader = New-Object IO.StreamReader([Console]::OpenStandardInput(), [Text.Encoding]::UTF8)
    $data = $reader.ReadToEnd() | ConvertFrom-Json
    $id = "$($data.sessionId)$($data.session_id)" -replace '[^\w-]', ''
    if (-not $id) { exit 0 }

    # 通知は「承認待ち」「質問中」だけを拾う
    if ($State -eq 'notify') {
        if ($data.notification_type -notin 'permission_prompt', 'elicitation_dialog') { exit 0 }
        $State = 'waiting'
    }
    if ($State -eq 'tool' -and $data.toolName -match 'ask_?user|ask_?questions') { $State = 'waiting' }
    if ($State -in 'tool', 'post', 'prompt') { $newState = 'working' } else { $newState = $State }

    $root = $PSScriptRoot
    $dir = Join-Path $root 'sessions'
    New-Item -ItemType Directory -Force $dir | Out-Null

    $mutex = New-Object Threading.Mutex($false, 'CopilotDashboard')
    try { [void]$mutex.WaitOne(3000) } catch [Threading.AbandonedMutexException] {}
    try {
        $file = Join-Path $dir "$id.json"
        $s = $null
        if (Test-Path $file) { $s = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json }
        if (-not $s) { $s = [pscustomobject]@{ folder = ''; task = ''; tool = ''; state = ''; time = 0 } }

        if ($data.cwd) { $s.folder = Split-Path $data.cwd -Leaf }
        if ($data.prompt) { $s.task = "$($data.prompt)" }
        if ($data.toolName) { $s.tool = "$($data.toolName)" }
        if ($s.state -ne $newState) { $s.state = $newState; $s.time = [DateTimeOffset]::Now.ToUnixTimeSeconds() }
        $s | ConvertTo-Json | Set-Content $file -Encoding UTF8

        $labels = @{ waiting = '確認中'; working = '対応中'; done = '完了' }
        $all = Get-ChildItem $dir -Filter *.json |
            Where-Object { $_.LastWriteTime -gt (Get-Date).AddHours(-24) } |
            ForEach-Object { Get-Content $_.FullName -Raw -Encoding UTF8 | ConvertFrom-Json }

        $columns = foreach ($key in 'waiting', 'working', 'done') {
            $items = @($all | Where-Object { $_.state -eq $key } | Sort-Object time -Descending)
            $cards = foreach ($i in $items) {
                $task = "$($i.task)"
                if ($task.Length -gt 100) { $task = $task.Substring(0, 100) + '…' }
                $f = [Net.WebUtility]::HtmlEncode($i.folder)
                $t = [Net.WebUtility]::HtmlEncode($task)
                $tool = [Net.WebUtility]::HtmlEncode($i.tool)
                "<div class='card'><b>$f</b><p>$t</p><small>$tool ・ <span data-t='$($i.time)'></span></small></div>"
            }
            "<section class='$key'><h2>$($labels[$key]) ($($items.Count))</h2>$($cards -join '')</section>"
        }

        $html = @"
<!DOCTYPE html>
<html lang="ja"><head><meta charset="utf-8"><meta http-equiv="refresh" content="3">
<title>Copilot ダッシュボード</title>
<style>
body{font-family:'Segoe UI',Meiryo,sans-serif;background:#1e1e1e;color:#ddd;margin:16px}
main{display:flex;gap:12px;flex-wrap:wrap;align-items:flex-start}
section{flex:1;min-width:240px}
.card{background:#2b2b2b;border-left:5px solid;border-radius:6px;padding:10px;margin-bottom:8px;overflow-wrap:anywhere}
.waiting .card{border-color:#f5a623}.working .card{border-color:#3b9cff}.done .card{border-color:#4caf50}
p{margin:6px 0}small{color:#999}
</style></head><body><main>$($columns -join '')</main>
<script>
for (const e of document.querySelectorAll('[data-t]'))
  e.textContent = Math.floor((Date.now() / 1000 - e.dataset.t) / 60) + '分経過';
</script></body></html>
"@
        $html | Set-Content (Join-Path $root 'index.html') -Encoding UTF8
    } finally { $mutex.ReleaseMutex() }
} catch {
    "$(Get-Date) $_" | Add-Content (Join-Path $PSScriptRoot 'error.log')
}
exit 0
