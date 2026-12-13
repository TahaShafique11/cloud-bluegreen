# Demo load test (PowerShell 5.1 or 7): once a second, call the orders API through the ALB and print
#   - the status code of GET /api/orders   (what a real user would get)
#   - which copy answered a health call    (color + version: shows the traffic split)
# The two are separate requests, so over many lines they show the split, not a per-line match.
# Ctrl+C prints a summary.
#
# Usage: .\scripts\loadtest.ps1 [-Alb <alb-dns-name>] [-ProjectName cc-taha] [-Interval 1]
#        (no -Alb: reads /<ProjectName>/alb/dns_name from SSM with the AWS CLI)
param(
    [string]$Alb = "",
    [string]$ProjectName = "cc-taha",
    [double]$Interval = 1
)

if (-not $Alb) {
    $Alb = aws ssm get-parameter --name "/$ProjectName/alb/dns_name" --query Parameter.Value --output text
    if (-not $Alb) { Write-Error "Could not read the ALB DNS name from SSM"; exit 1 }
}

function Get-StatusCode([string]$Url) {
    try {
        return [int](Invoke-WebRequest -Uri $Url -TimeoutSec 3 -UseBasicParsing).StatusCode
    } catch {
        # 4xx/5xx throw in both PowerShell 5.1 and 7; the response is on the exception.
        if ($_.Exception.Response) { return [int]$_.Exception.Response.StatusCode }
        return 0
    }
}

$ok = 0; $bad = 0
Write-Host "Load test on http://$Alb   (Ctrl+C to stop)"
Write-Host "time      GET /api/orders   health answered by"
try {
    while ($true) {
        $code = Get-StatusCode "http://$Alb/api/orders"
        try {
            $h = Invoke-RestMethod -Uri "http://$Alb/api/orders/health" -TimeoutSec 3
            $who = "$($h.color) $($h.version)"
        } catch { $who = "(no answer)" }

        $whoColor = switch -Wildcard ($who) { "green*" { "Green" } "blue*" { "Cyan" } default { "Gray" } }
        $time = Get-Date -Format "HH:mm:ss"
        if ($code -ge 200 -and $code -lt 300) {
            $ok++
            Write-Host ("{0}     {1}            " -f $time, $code) -NoNewline
        } else {
            $bad++
            Write-Host ("{0}  " -f $time) -NoNewline
            Write-Host ("!! {0}            " -f $code) -ForegroundColor Red -NoNewline
        }
        Write-Host $who -ForegroundColor $whoColor
        Start-Sleep -Milliseconds ([int]($Interval * 1000))
    }
} finally {
    Write-Host ""
    Write-Host ("Summary: {0} requests, {1} OK, {2} errors" -f ($ok + $bad), $ok, $bad)
}
