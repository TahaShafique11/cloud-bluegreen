# Demo load test (PowerShell 5.1 or 7, NOT TESTED; loadtest.sh is the tested one): sign up a
# throwaway customer, then once a second call GET /api/orders through the ALB and print the status
# code and which copy answered (color + version). Both come from the same request (the X-Served-By
# header). Ctrl+C prints a summary.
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

# GET /api/orders needs a login: sign up a customer with a random password and keep the cookie.
$signup = @{ name = "Load test"; email = "probe-$([guid]::NewGuid().ToString('N'))@example.com"; password = [guid]::NewGuid().ToString('N') }
try {
    Invoke-WebRequest -Uri "http://$Alb/api/users/signup" -Method Post -ContentType "application/json" `
        -Body ($signup | ConvertTo-Json) -SessionVariable session -TimeoutSec 10 -UseBasicParsing | Out-Null
} catch { Write-Error "Could not sign up a test customer: $_"; exit 1 }

function Get-Answer([string]$Url) {
    try {
        $r = Invoke-WebRequest -Uri $Url -WebSession $session -TimeoutSec 3 -UseBasicParsing
        return @{ Code = [int]$r.StatusCode; Who = "$($r.Headers['X-Served-By'])" }
    } catch {
        # 4xx/5xx throw in both PowerShell 5.1 and 7; the response is on the exception.
        $r = $_.Exception.Response
        if (-not $r) { return @{ Code = 0; Who = "" } }
        # 5.1 has a header table, 7 has GetValues().
        try { $who = "$($r.Headers.GetValues('X-Served-By'))" } catch { $who = "" }
        return @{ Code = [int]$r.StatusCode; Who = $who }
    }
}

$ok = 0; $bad = 0
Write-Host "Load test on http://$Alb   (Ctrl+C to stop)"
Write-Host "time      GET /api/orders   answered by"
try {
    while ($true) {
        $answer = Get-Answer "http://$Alb/api/orders"
        $code = $answer.Code
        $who = if ($answer.Who) { $answer.Who } else { "(no answer)" }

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
