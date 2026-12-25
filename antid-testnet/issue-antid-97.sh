#!/usr/bin/env bash
# BSC 测试网（chainId 97）AntID 发放脚本
# 用途：用 AntID 合约的免验证发放通道 mintTo（发放到指定地址）给白名单地址各发 1 枚 AntID，
#       并给其中需要做「转账成功分支」验收的测试地址各转 0.05 tBNB。
# 要求：执行环境需装有 Foundry（cast）；PRIVATE_KEY 必须是合约的 promoMinter（发放地址）。
# 说明：本脚本只操作测试网 97，不含主网 56 的任何地址。
set -euo pipefail

CHAIN_ID=97
RPC_URL="${BSC_TESTNET_RPC:-https://bsc-testnet-rpc.publicnode.com}"
ANTID_ADDRESS="${ANTID_ADDRESS:-0x1c8EaF621FFe3b426AaF3A5eD288E71941DF56aC}"
EXPECTED_MINTER="${EXPECTED_MINTER:-0x1fc41ED794BF6f5E84B95b51A1741EDcb653cCD6}"
FUND_AMOUNT="${FUND_AMOUNT:-0.05ether}"     # 每个测试地址的 tBNB 转账金额
MIN_BALANCE_WEI="49000000000000000"         # 余额低于 0.049 tBNB 才补，避免重复转账
DRY_RUN="${DRY_RUN:-0}"                     # 1 = 只模拟不广播

# 需要发放 AntID 的地址（第 1、2 个为测试钱包，第 3 个为用户地址，不转 BNB）
RECIPIENTS=(
  "0x5323840c0b143B9aBbFbf3E3828255958D1AC2Ae"
  "0x9a8b00a7E58A19C23987E8adDeFad0464DCC203d"
  "0xe4a06c8F4DF3b896cC3be6e2d3ECb4733323070F"
)
FUND_TARGETS=(
  "0x5323840c0b143B9aBbFbf3E3828255958D1AC2Ae"
  "0x9a8b00a7E58A19C23987E8adDeFad0464DCC203d"
)

need() { command -v "$1" >/dev/null 2>&1 || { echo "缺少命令：$1（需要 Foundry 的 cast）" >&2; exit 1; }; }
need cast
need jq

: "${PRIVATE_KEY:?请以环境变量传入发放地址（promoMinter）私钥，勿写入文件或仓库}"

SIGNER=$(cast wallet address --private-key "$PRIVATE_KEY")
if [ "$(echo "$SIGNER" | tr 'A-F' 'a-f')" != "$(echo "$EXPECTED_MINTER" | tr 'A-F' 'a-f')" ]; then
  echo "私钥对应的地址是 $SIGNER，不是本合约的发放地址 $EXPECTED_MINTER，已终止。" >&2
  exit 1
fi
if [ "$(cast chain-id --rpc-url "$RPC_URL")" != "$CHAIN_ID" ]; then
  echo "RPC 不是 BSC 测试网 97，已终止。" >&2
  exit 1
fi

echo "网络：BSC 测试网 $CHAIN_ID"
echo "AntID 合约：$ANTID_ADDRESS"
echo "发放地址：$SIGNER"
echo "发放通道封存状态：$(cast call "$ANTID_ADDRESS" 'promoSealed()(bool)' --rpc-url "$RPC_URL")"
echo "发放地址余额：$(cast balance "$SIGNER" --ether --rpc-url "$RPC_URL") tBNB"
echo "模式：$([ "$DRY_RUN" = "1" ] && echo 仅模拟 || echo 广播)"
echo

OUT_DIR="$(cd "$(dirname "$0")" && pwd)/out"
mkdir -p "$OUT_DIR"
STAMP=$(date +%Y%m%d-%H%M%S)
RECORD="$OUT_DIR/tx-$STAMP.json"
echo '{"chainId":97,"antId":"'"$ANTID_ADDRESS"'","minter":"'"$SIGNER"'","items":[]}' > "$RECORD"

record() { # kind, target, txhash, tokenId
  jq --arg k "$1" --arg t "$2" --arg h "$3" --arg id "$4" \
     '.items += [{kind:$k,target:$t,txHash:$h,tokenId:(if $id=="" then null else ($id|tonumber) end)}]' \
     "$RECORD" > "$RECORD.tmp" && mv "$RECORD.tmp" "$RECORD"
}

send() { # 参数为 cast send 的其余参数；返回 tx hash
  if [ "$DRY_RUN" = "1" ]; then
    cast call "$@" --rpc-url "$RPC_URL" >/dev/null && echo "0x(dry-run)"
  else
    cast send "$@" --rpc-url "$RPC_URL" --private-key "$PRIVATE_KEY" --json | jq -r '.transactionHash'
  fi
}

# 1) 逐个发放 AntID（每地址最多 1 枚，已持有则跳过）
for addr in "${RECIPIENTS[@]}"; do
  bal=$(cast call "$ANTID_ADDRESS" 'balanceOf(address)(uint256)' "$addr" --rpc-url "$RPC_URL")
  if [ "$bal" != "0" ]; then
    echo "[跳过] $addr 已持有 AntID $bal 枚"
    record "antid" "$addr" "" ""
    continue
  fi
  echo "[发放] $addr"
  if [ "$DRY_RUN" = "1" ]; then
    tid=$(cast call "$ANTID_ADDRESS" 'mintTo(address)(uint256)' "$addr" --from "$SIGNER" --rpc-url "$RPC_URL")
    echo "       模拟结果 tokenId=$tid"
    record "antid" "$addr" "0x(dry-run)" "$tid"
  else
    hash=$(send "$ANTID_ADDRESS" 'mintTo(address)' "$addr" --from "$SIGNER")
    tid=$(cast call "$ANTID_ADDRESS" 'passTokenOf(address)(uint256)' "$addr" --rpc-url "$RPC_URL")
    echo "       tx=$hash tokenId=$tid"
    record "antid" "$addr" "$hash" "$tid"
  fi
done

# 2) 给两个测试地址各转 0.05 tBNB（余额已够则跳过）
for addr in "${FUND_TARGETS[@]}"; do
  wei=$(cast balance "$addr" --rpc-url "$RPC_URL")
  if [ "$wei" -ge "$MIN_BALANCE_WEI" ]; then
    echo "[跳过] $addr 余额 $(cast balance "$addr" --ether --rpc-url "$RPC_URL") tBNB，无需补款"
    continue
  fi
  echo "[转账] $addr <- $FUND_AMOUNT"
  if [ "$DRY_RUN" = "1" ]; then
    echo "       模拟：不广播"
    record "bnb" "$addr" "0x(dry-run)" ""
  else
    hash=$(send "$addr" --value "$FUND_AMOUNT" --from "$SIGNER")
    echo "       tx=$hash"
    record "bnb" "$addr" "$hash" ""
  fi
done

echo
echo "记录文件：$RECORD"
jq . "$RECORD"
