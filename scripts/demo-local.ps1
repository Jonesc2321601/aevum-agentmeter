# AgentMeter — offline one-command demo (Windows / PowerShell).
#
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts/demo-local.ps1
#
# Starts a plain anvil chain (id 44005, Shanghai EVM, no testnet fork, no faucet),
# deploys a 6-decimal tUSD8 stand-in plus Meter, starts the metered API, then runs
# two agents: a normal one and a gasless one.
$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $PSScriptRoot
$Rpc = 'http://127.0.0.1:8546'
$Port = if ($env:PORT) { $env:PORT } else { '8402' }

# anvil's well-known development accounts: nothing here is a secret.
$DeployerKey = '0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80' # account 0, payer
$ProviderKey = '0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d' # account 1, API provider
$RelayerKey = '0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a'  # account 2, gas relayer

$anvil = $null
$api = $null
try {
  Write-Host '== 1/5 starting anvil (local chain 44005, Shanghai EVM)'
  $anvil = Start-Process -FilePath 'anvil' -ArgumentList '--chain-id', '44005', '--hardfork', 'shanghai', '--port', '8546', '--silent' -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 3

  Write-Host '== 2/5 deploying the tUSD8 stand-in + Meter'
  Push-Location "$Root\contracts"
  # native tools write progress to stderr; do not let that abort the script
  $ErrorActionPreference = 'Continue'
  $out = (& forge script script/DeployLocal.s.sol:DeployLocal --rpc-url $Rpc --private-key $DeployerKey --broadcast 2>&1 | Out-String)
  $ErrorActionPreference = 'Stop'
  # read the addresses back from forge's broadcast record: [0] the token, [1] Meter
  $record = Join-Path $Root 'contracts\broadcast\DeployLocal.s.sol\44005\run-latest.json'
  if (-not (Test-Path $record)) { throw "deploy failed:`n$out" }
  $txs = (Get-Content $record -Raw | ConvertFrom-Json).transactions
  $token = $txs[0].contractAddress
  $meter = $txs[1].contractAddress
  if (-not $token -or -not $meter) { throw "deploy failed:`n$out" }
  Write-Host "   token $token"
  Write-Host "   meter $meter"
  Pop-Location

  Write-Host "== 3/5 starting the metered API on :$Port"
  Push-Location "$Root\service"
  if (-not (Test-Path node_modules)) { & npm.cmd install --no-audit --no-fund | Out-Null }
  $env:RPC_URL = $Rpc
  $env:CHAIN_ID = '44005'
  $env:METER = $meter
  $env:TOKEN = $token
  $env:PORT = $Port
  $env:PROVIDER_KEY = $ProviderKey
  $api = Start-Process -FilePath 'node' -ArgumentList 'meter402.mjs' -PassThru -WindowStyle Hidden
  Start-Sleep -Seconds 4

  Write-Host '== 4/5 running the agent that pays its own gas'
  $env:API = "http://127.0.0.1:$Port"
  $env:AGENT_KEY = $DeployerKey
  Write-Host '-- tab sized to exactly the planned spend: the next call must be refused'
  $env:CAP_MULT = '1'
  & node agent.mjs 3
  Write-Host ''
  Write-Host '-- same agent, tab with 2x headroom: the unused escrow comes back on close'
  $env:CAP_MULT = '2'
  & node agent.mjs 3
  Write-Host ''
  $env:CAP_MULT = '1'

  Write-Host '== 5/5 running the agent that holds tUSD8 but zero gas'
  $env:AGENT_KEY = $DeployerKey   # the funder that mints tUSD8 to the fresh agent
  $env:RELAYER_KEY = $RelayerKey
  & node agent-gasless.mjs 3
  Pop-Location
}
finally {
  if ($api) { Stop-Process -Id $api.Id -Force -ErrorAction SilentlyContinue }
  if ($anvil) { Stop-Process -Id $anvil.Id -Force -ErrorAction SilentlyContinue }
  Get-Process anvil -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Write-Host ''
  Write-Host 'done - anvil and the API have been stopped.'
}