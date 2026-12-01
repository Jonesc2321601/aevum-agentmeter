# AgentMeter — one-command local demo (Windows / PowerShell; see scripts/demo.sh for bash).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/demo.ps1
#
# Forks Aevum testnet locally (real tUSD8 bytecode, no faucet needed), deploys a 6-decimal
# token + Meter, starts the metered API, then runs two agents: a normal one and a gasless one.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Rpc = 'http://127.0.0.1:8546'
$Port = if ($env:PORT) { $env:PORT } else { '8402' }
$DeployerKey = '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80'

$anvil = $null
$api = $null
try {
  Write-Host '== 1/5 starting anvil (fork of Aevum testnet, chain 44005)'
  $anvil = Start-Process -FilePath 'anvil' -ArgumentList '--fork-url', 'https://rpc-test.qday.info', '--chain-id', '44005', '--hardfork', 'shanghai', '--port', '8546', '--silent' -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 7

  Write-Host '== 2/5 deploying mock tUSD8 + Meter'
  Push-Location "$Root\contracts"
  $tokenOut = & forge create src/mocks/MockUSD8.sol:MockUSD8 --rpc-url $Rpc --private-key $DeployerKey --broadcast 2>&1
  $token = ($tokenOut | Select-String 'Deployed to:').ToString().Split(':')[1].Trim()
  $meterOut = & forge create src/Meter.sol:Meter --rpc-url $Rpc --private-key $DeployerKey --broadcast --constructor-args $token 2>&1
  $meter = ($meterOut | Select-String 'Deployed to:').ToString().Split(':')[1].Trim()
  Write-Host "   token $token"
  Write-Host "   meter $meter"

  Write-Host '== 3/5 funding the demo agents'
  & cast send $token 'mint(address,uint256)' 0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266 100000000 --rpc-url $Rpc --private-key $DeployerKey | Out-Null
  Pop-Location

  Write-Host "== 4/5 starting the metered API on :$Port"
  Push-Location "$Root\service"
  if (-not (Test-Path node_modules)) { & npm.cmd install --no-audit --no-fund | Out-Null }
  $env:RPC_URL = $Rpc; $env:METER = $meter; $env:TOKEN = $token; $env:PORT = $Port
  $api = Start-Process -FilePath 'node' -ArgumentList 'meter402.mjs' -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 4

  Write-Host '== 5/5 running the agents'
  (Invoke-WebRequest -UseBasicParsing "http://127.0.0.1:$Port/health").Content
  $env:API = "http://127.0.0.1:$Port"
  Write-Host ''
  & node agent.mjs 5
  Write-Host ''
  & node agent-gasless.mjs 3
  Pop-Location
}
finally {
  if ($api) { Stop-Process -Id $api.Id -Force -ErrorAction SilentlyContinue }
  if ($anvil) { Stop-Process -Id $anvil.Id -Force -ErrorAction SilentlyContinue }
  Get-Process anvil -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Write-Host ''
  Write-Host 'done — anvil and the API have been stopped.'
}