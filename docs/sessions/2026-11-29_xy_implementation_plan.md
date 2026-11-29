# 湘雅预处理实施规划

根据用户确认，XY 采用清华的共享解剖重建方式。已在[实施清单](../../PLAN.md)列出原配置和入口、逐被试 rest 到 task 依赖、头动修正与发布、XCP-D 验收、首人验证及重试顺序。11 月 28 日已确定的科学参数和预处理后逐 run 质控口径继续适用。

集群只读核对时，项目检出为 `8eac226`，XY BIDS 目录可见，主配置 XY 输入仍为空。清华示例 `sub-THU202311180133` 的共享重建包含非空的 recon-all.done、双侧 white/pial 及 aseg.mgz。当前两个 fMRIPrep 入口分别在各自 scope 的日志目录加锁，25.2.7 头动脚本限定 THU/task；这两处已列入待适配事项。本次交付为实施计划，尚未提交 XY 计算作业。

## 按最新指令实施步骤 1、3

用户取消首人验证，直接实施全批 rest fMRIPrep／FreeSurfer 与 task 复用。XY 主配置接入正式 BIDS，控制作业冻结清单并逐被试核对任务覆盖。task 通过 rest 回执按 ID 接续，使用稀疏数组；两个入口共用同一被试重建写锁。头动修正、XCP-D 和事后科学质控另行执行。

本地定向测试共 20 项，19 项通过、1 项跳过；新增回归用例覆盖 rest-only 被试造成的索引空档与缺少 rest 完成记录。三个 sbatch 通过 Bash 语法检查。执行版本 `759ffac` 已推送并快进同步到集群，执行时集群工作区干净。登录节点以 uv 0.10.12 更新项目基础环境，Python 3.11 离线 `uv sync --check` 及 `uv pip check` 均通过。

北京时间 19:26 从 `/ibmgpfs/cuizaixu_lab/xuhaoshu/projects/efny-pipeline` 执行以下提交，Slurm 19.05.8 的控制作业 `15626285` 在 fat20 运行 11 秒，COMPLETED 0:0。

```bash
logs=outputs/logs/neuroimaging/fmriprep/XY/rest
sbatch --parsable --chdir="$PWD" --output="$logs/prepare_%j.out" --error="$logs/prepare_%j.err" scripts/neuroimaging/submit_xy_fmriprep.sbatch
```

- 输入为 `/ibmgpfs/cuizaixu_lab/Public_Data/EFNY/XY/BIDS`。控制作业生成两个 scope 的清单和 `outputs/tables/neuroimaging/fmriprep/XY/task/acquired_runs.csv`；逐被试对账共 134 行，rest 402、SST 132、nback 132、switch 130 段。
- rest 数组 `15626286` 共 134 个被试；task 数组 `15626287` 共 132 个被试，调度器实际依赖为 `aftercorr:15626286_*`。逐行核对两份提交回执和两份冻结名单的 132 个被试 ID 与数组索引，均相符。仅 rest 的被试是 `sub-XY202405300148` 和 `sub-XY202411140202`。
- 两份回执分别为 `outputs/logs/neuroimaging/fmriprep/XY/rest/submitted_20261129T112639048614.csv` 和 `outputs/logs/neuroimaging/fmriprep/XY/task/submitted_20261129T112639135755.csv`。两组均使用 25.2.5 镜像、q_fat_c、high_c、每被试 6 核和单数组上限 72。输出为 `data/interim/neuroimaging/fmriprep/XY/{rest,task}/`，共享解剖重建为 `data/interim/neuroimaging/freesurfer/XY/`。
- 19:27:03 队列快照为 rest 3 RUNNING、131 PENDING，task 132 PENDING；现场可见前三名被试的共享重建锁及正式容器启动命令。此为批量提交与依赖验收，处理完成及科学 QC 待后续核对。
