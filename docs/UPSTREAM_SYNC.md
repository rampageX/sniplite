# 同步上游

上游为 [MrTangLuyao/sniplite](https://github.com/MrTangLuyao/sniplite)。

在 GitHub 的 **Actions → Sync upstream → Run workflow** 中选择 main 手动运行。流程会检查上游 main，合并到新的同步分支，运行 Zig 测试和 Windows 交叉编译，通过后创建指向本仓库 main 的 PR。检查 PR 后再合并。上游没有新提交时不会创建分支。

发生冲突或验证失败时流程会停止，不修改 main。可在本地创建分支、合并上游并解决冲突后提交 PR。同步分支已存在时请查看现有 PR。若同步需要更新工作流，或仓库禁止 Actions 创建 PR，可在仓库 Secrets 中配置具有内容、工作流和 PR 写权限的 `UPSTREAM_SYNC_TOKEN`。

发布新版时，更新 `src/core/config.zig`、`build.zig.zon`、Windows 版本资源及安装包版本，并添加 `docs/releases/vX.Y.Z.md`。合并到 main 后 Release 流程会构建并发布。也可以在 Actions 手动运行 Release。已有版本不会被覆盖。
