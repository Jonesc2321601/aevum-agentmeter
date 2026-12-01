# AgentMeter - one-command demo against the REAL tUSD8 (Windows / PowerShell).
#
#   $env:PK = '0x<private key of an Aevum testnet account that holds tQDAY and tUSD8>'
#   $env:PATH = "path\to\foundry;$env:PATH"
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/demo.ps1
#
# Runs a local anvil fork of Aevum testnet (same chain id, same tUSD8 bytecode, no faucet
# round trip), deploys Meter on the fork, starts the metered API and pays it with the agent.
# If you have no funded testnet account, use scripts/demo-local.ps1 instead - it runs the
# same flow with a local 6-decimal token and needs nothing.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Rpc = 'http://127.0.0.1:8546'
$Port = if ($env:PORT) { $env:PORT } else { '8402' }
$Tusd8 = '0x456569838f1d43009A91ebA4263147Afd7233483'

if (-not $env:PK) {
  Write-Host 'Set $env:PK to a private key funded with tQDAY and tUSD8 on Aevum testnet.'
  Write-Host 'No funded key? Run scripts/demo-local.ps1 - it needs nothing but foundry and node.'
  exit 1
}

$anvil = $null
$api = $null
try {
  Write-Host '== 1/5 starting anvil (fork of Aevum testnet, chain 44005)'
  $anvil = Start-Process -FilePath 'anvil' -ArgumentList '--fork-url', 'https://rpc-test.qday.info', '--chain-id', '44005', '--hardfork', 'shanghai', '--port', '8546', '--silent' -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 8

  Write-Host '== 2/5 deploying Meter against the canonical tUSD8'
  Push-Location "$Root\contracts"
  $ErrorActionPreference = 'Continue'
  $out = (& forge script script/Deploy.s.sol:DeployMeter --rpc-url $Rpc --private-key $env:PK --broadcast 2>&1 | Out-String)
  $ErrorActionPreference = 'Stop'
  $record = Join-Path $Root 'contracts\broadcast\Deploy.s.sol\44005\run-latest.json'
  if (-not (Test-Path $record)) { throw "deploy failed:`n$out" }
  $meter = (Get-Content $record -Raw | ConvertFrom-Json).transactions[0].contractAddress
  Write-Host "   token $Tusd8"
  Write-Host "   meter $meter"
  Pop-Location

  Write-Host "== 3/5 starting the metered API on :$Port"
  Push-Location "$Root\service"
  if (-not (Test-Path node_modules)) { & npm.cmd install --no-audit --no-fund | Out-Null }
  $env:RPC_URL = $Rpc
  $env:CHAIN_ID = '44005'
  $env:METER = $meter
  $env:TOKEN = $Tusd8
  $env:PORT = $Port
  $env:PROVIDER_KEY = $env:PK
  $api = Start-Process -FilePath 'node' -ArgumentList 'meter402.mjs' -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 4

  Write-Host '== 4/5 paying for calls out of a tab'
  $env:API = "http://127.0.0.1:$Port"
  $env:AGENT_KEY = $env:PK
  $env:CAP_MULT = '1'
  & node agent.mjs 3
  Write-Host ''
  Write-Host '-- same agent, tab with 2x headroom: the unused escrow comes back on close'
  $env:CAP_MULT = '2'
  & node agent.mjs 3

  Write-Host ''
  Write-Host '== 5/5 done - the gasless path needs an unfunded agent and a relayer, see agent-gasless.mjs'
  Pop-Location
}
finally {
  if ($api) { Stop-Process -Id $api.Id -Force -ErrorAction SilentlyContinue }
  if ($anvil) { Stop-Process -Id $anvil.Id -Force -ErrorAction SilentlyContinue }
  Get-Process anvil -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Write-Host ''
  Write-Host 'done - anvil and the API have been stopped.'
}