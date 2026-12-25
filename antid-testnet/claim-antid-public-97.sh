#!/usr/bin/env bash
# BSC 测试网 97：AntID 公开领取通道（claimPass 路径），不需要 promoMinter 私钥。
# 前提：领取地址本人持有私钥（declareBinding 与 claimPass 都必须由该地址签名），
#       且该地址与 agent 地址都有少量 tBNB 付 gas。
# 流程：1) 给 agent 地址公开铸 MockAgentId 2) 领取地址 declareBinding(agent)
#       3) agent 向 AntID 转入申报金额（合约原路退回）4) 领取地址 claimPass()
# 用法：
#   WALLET_PK=0x… AGENT_PK=0x… ./claim-antid-public-97.sh
# 说明：agent 与领取地址不能相同；一个 agent 只能绑定一个领取地址。
set -euo pipefail

RPC_URL="${BSC_TESTNET_RPC:-https://bsc-testnet-rpc.publicnode.com}"
ANTID_ADDRESS="0x1c8EaF621FFe3b426AaF3A5eD288E71941DF56aC"
MOCK_AGENT_ID="0x4585141F2390E3B873DfB5a77796f5Ce4792Eaef"

: "${WALLET_PK:?请传入领取地址私钥（环境变量，勿落盘）}"
: "${AGENT_PK:?请传入 agent 地址私钥（环境变量，勿落盘）}"

W=$(cast wallet address --private-key "$WALLET_PK")
G=$(cast wallet address --private-key "$AGENT_PK")
[ "$W" != "$G" ] || { echo "领取地址与 agent 地址不能相同" >&2; exit 1; }
[ "$(cast chain-id --rpc-url "$RPC_URL")" = "97" ] || { echo "RPC 不是测试网 97" >&2; exit 1; }

echo "领取地址：$W（余额 $(cast balance "$W" --ether --rpc-url "$RPC_URL") tBNB）"
echo "agent 地址：$G（余额 $(cast balance "$G" --ether --rpc-url "$RPC_URL") tBNB）"
[ "$(cast call "$ANTID_ADDRESS" 'balanceOf(address)(uint256)' "$W" --rpc-url "$RPC_URL")" = "0" ] \
  || { echo "该地址已持有 AntID，无需领取" >&2; exit 1; }

if [ "$(cast call "$MOCK_AGENT_ID" 'balanceOf(address)(uint256)' "$G" --rpc-url "$RPC_URL")" = "0" ]; then
  echo "[1/4] 给 agent 公开铸 MockAgentId"
  cast send "$MOCK_AGENT_ID" 'mint(address,uint256)' "$G" 1 \
    --private-key "$WALLET_PK" --rpc-url "$RPC_URL" --json | jq -r '.transactionHash'
fi

echo "[2/4] 申报绑定"
cast send "$ANTID_ADDRESS" 'declareBinding(address)' "$G" \
  --private-key "$WALLET_PK" --rpc-url "$RPC_URL" --json | jq -r '.transactionHash'
AMOUNT=$(cast call "$ANTID_ADDRESS" 'declarationOf(address)(address,uint256,uint256)' "$W" \
  --rpc-url "$RPC_URL" --json | jq -r '.[1]')
echo "       申报金额 $AMOUNT wei（验证后退回）"

echo "[3/4] agent 转入验证款"
cast send "$ANTID_ADDRESS" --value "$AMOUNT" \
  --private-key "$AGENT_PK" --rpc-url "$RPC_URL" --json | jq -r '.transactionHash'

echo "[4/4] 领取 AntID"
cast send "$ANTID_ADDRESS" 'claimPass()' \
  --private-key "$WALLET_PK" --rpc-url "$RPC_URL" --json | jq -r '.transactionHash'

TID=$(cast call "$ANTID_ADDRESS" 'passTokenOf(address)(uint256)' "$W" --rpc-url "$RPC_URL")
echo "完成：tokenId=$TID，balanceOf=$(cast call "$ANTID_ADDRESS" 'balanceOf(address)(uint256)' "$W" --rpc-url "$RPC_URL")"
