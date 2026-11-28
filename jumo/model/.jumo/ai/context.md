# Jumo AI Context

This file is context for `.jumo/ai/ai-task.md`. Follow the selected AI task, not a generic fix task.

## Project
/Users/zuowenjian/devspace/rust/x-topology/wist-design/jumo/model

## Active View
Code Quality

## Active Domain


## Selected Element
file `wist-agentd/src/exec/execution_support.rs`

## Model Summary
代码质量报告为采集快照，重构前须核对当前源码；下方度量为派发任务时的值，任务完成后须重算并比较。

## Quality Target

目标：file `wist-agentd/src/exec/execution_support.rs`

### 基线度量（派发任务时采集）
- 代码行 265 行（拆分敏感）
- 文件复杂度密度 313.2/KLOC（6/10 档）（拆分敏感）
- 最大圈复杂度 11
- 最长函数 34 行
- 超圈复杂度函数 0 个
- 超长函数 0 个
- 行覆盖率 —
- 目标告警数 0 条

### 主要问题函数
- `wist-agentd/src/exec/execution_support.rs:237` `find_duplicate_reporting_execution_async` 圈复杂度 11 · 长度 34 行
- `wist-agentd/src/exec/execution_support.rs:91` `find_duplicate_reporting_execution` 圈复杂度 10 · 长度 34 行
- `wist-agentd/src/exec/execution_support.rs:272` `find_duplicate_history_execution_async` 圈复杂度 10 · 长度 29 行
- `wist-agentd/src/exec/execution_support.rs:209` `find_duplicate_running_execution_async` 圈复杂度 10 · 长度 27 行
- `wist-agentd/src/exec/execution_support.rs:126` `find_duplicate_history_execution` 圈复杂度 9 · 长度 29 行

### 目标相关告警
- 无

### 报告与复算
- 报告：`/Users/zuowenjian/devspace/rust/x-topology/wist-design/jumo/model/impl/code-quality.json`
- 复算命令：`jumo-code code-quality /Users/zuowenjian/devspace/rust/x-topology/wist-design --out /Users/zuowenjian/devspace/rust/x-topology/wist-design/jumo/model/impl/code-quality.json`

## Diagnostics
- none

## Related Files
- /Users/zuowenjian/devspace/rust/x-topology/wist-design/jumo/model/impl/code-quality.json

## Source Snippets
No source snippets were available.

## Working Rules
- Use `.jumo/ai/ai-task.md` as the task source.
- Keep changes focused on relevant `.mju`, `layout.json`, or necessary documentation files.
- Do not introduce duplicate definitions.
- Run the relevant `jumo verify .` / `jumo readiness .`, or the project's existing validation command.
