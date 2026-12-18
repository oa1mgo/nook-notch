# opencode 2.x 原始证据（fixtures）

> 本目录是 [`docs/specs/2026-06-17-opencode-v1.17-compatibility-matrix.md`](../../2026-06-17-opencode-v1.17-compatibility-matrix.md) 引用的**原始落盘证据**副本。
> 原件在 `/tmp`（`/tmp/oc-spike/` 与 `/tmp/nook-verify/`），系统清理 `/tmp` 后即消失；此处固化以保证文档里的每个数字可复核。
> 固化时间：2026-12-18。

## 两套证据池

| 池 | 文件 | 内容 | 规模 |
|---|---|---|---|
| A 基线 | `poolA-baseline-2026-12-16.jsonl` | 2026-12-16 单轮（含一次工具调用 + 一次权限请求，**无 question 表单**） | 40 events / 30 types / 1 session |
| B 复测 | `poolB-*.jsonl`（13 个文件） | 2026-12-17 各场景复测 | union 48 types |

池 B 的 13 个文件 = 场景复测 12 个（`poolB-events-cancel` / `-fail1` / `-formr` / `-intr` / `-intr2` / `-intrtool` / `-multi` / `-multir` / `-perm1` / `-run` / `-shared` / `-shared2`）+ 首轮探针 `poolB-events.jsonl`（39 events / 29 types，无工具调用故无 `permission.*` / `session.tool.*`）。

场景 → 文件的对应关系见 spec §5「池 B 各场景 → 输出文件」表。

## 行格式

- 池 A：每行**顶层与 `payload.type` 都有** `type`（两者恒相等）。
- 池 B：只有顶层 `type`。

解析脚本优先读顶层 `type`，缺失时回退 `payload.type`。

复核脚本（两池通用）：

```bash
python3 - <<'PY'
import json, glob, collections
def types(files):
    s = set()
    for f in files:
        for line in open(f):
            line = line.strip()
            if line:
                d = json.loads(line)
                s.add(d.get('type') or d.get('payload', {}).get('type'))
    return s
A = types(['poolA-baseline-2026-12-16.jsonl'])
B = types(glob.glob('poolB-*.jsonl'))
print('pool A:', len(A), 'types')
print('pool B union:', len(B), 'types')
print('B only:', len(B - A))
print('never observed:', sorted({
    'session.tool.input.delta', 'session.tool.durable', 'session.retry.scheduled',
    'session.compaction.started', 'session.compaction.ended', 'session.compaction.failed',
    'session.compaction.delta', 'session.deleted',
} - (A | B)))
PY
```

预期输出：`pool A: 30 types` / `pool B union: 48 types` / `B only: 19`（10 个功能型 + 9 个配置类噪声）/ never observed 全部命中。

## 探针模板

- `probe-template.js` —— 2026-12-16 的 2.x 事件订阅探针（`export default { id, setup(ctx) }`，订阅 `ctx.event.subscribe` 并落盘）。原路径 `/tmp/oc-spike/probe/index.js`。
- `probe-opencode.json` —— 与之配套的 `opencode.json`（`"plugins": ["./probe"]`，`"permission": {"bash": "ask"}`）。

重跑方法见 spec §5「复测方法（2.x）」。

## 注意事项

- 文件内 `tokens` 字段是模型 usage 计数（`input`/`output`/`reasoning`/`cache`），**不是凭据**；本目录不含任何密钥。
- 池 B 的 `events-shared*.jsonl` 记录了共享 service 下两个 cwd 的并发事件，用于验证跨目录广播行为。
