# 湘雅静息态头动修正与 XCP-D

输入为集群项目下的 STC `data/interim/neuroimaging/fmriprep/XY/rest/`，原 BIDS 为
`/ibmgpfs/cuizaixu_lab/Public_Data/EFNY/XY/BIDS`。使用原静息态数组冻结的全体 134 人名单，
各 3 个 run；沿用 25.2.5 影像与逐被试完成记录。先在独立暂存目录使用 25.2.7 的
FSLMotionParams、ExpandModel、50 mm Power FD 以及 FD > 0.5 mm 或标准化 DVARS > 1.5 的异常帧规则重算。
静息态保留所有非头动列的原始文本表示。计算作业每人 3 核、容器内数值线程为 1。

GPFS 的组文件数限额一度阻止在项目目录创建空文件。使用同一集群账户的私有暂存目录
`~/efny_staging/xy_rest_motion_20261201/`，从 Git 提交 `48880ea` 执行数组 `15644542`。
提交前核对 134 个完成记录、402 对 HMC 变换与参考影像，并冻结上游完成时间。
134 个元素均为 COMPLETED；每份日志均记录三个 run 成功。用户授权清理已完成被试的静息态重启缓存，
作业 `15644616` 限定在 `data/interim/neuroimaging/fmriprep/XY/work/<subject>/`，
先检查各被试、保留的影像、HMC 及正式衍生物的符号链接。授权范围不含任务态缓存或 FreeSurfer。

发布使用 `refresh_thu_rest_confounds.sbatch --xy-rest --source <batch>/corrected --apply`。
批次目录保存 `subjects.txt`、`upstream.json`、`motion_job.txt` 和 `command.txt`；
发布核验 Slurm 终态、全部 run 的输入身份、帧数、非头动列、JSON、24 个头动项、FD 和异常帧。
备份原始 TSV、JSON 和完成标记后发布。XCP-D 提交和启动均检查本被试修正版本、上游完成时间及整批发布记录。

正式发布使用配置 `configs/neuroimaging_stc.json`、集群干净检出 `4d2a6de`。
归档作业 `15644679` 将 25.2.7 生成物、原清单、完成时间快照及作业日志保存到集群项目
`outputs/logs/neuroimaging/fmriprep/XY/rest/motion_25_2_7_15644542/`。
以下为从该项目根目录执行的阶段入口；Slurm 回执保存在上述目录。

```bash
batch="$PWD/outputs/logs/neuroimaging/fmriprep/XY/rest/motion_25_2_7_15644542"
# Audit and publish job 15644680, after successful staging
sbatch -p q_fat_c --qos=high_c --dependency=afterok:15644679 --kill-on-invalid-dep=yes \
    --output="$batch/audit_%j.out" --error="$batch/audit_%j.err" \
    scripts/neuroimaging/refresh_thu_rest_confounds.sbatch \
    --xy-rest --source "$batch/corrected" --apply

# Job 15644681 executes this command only after successful publication.
uv run --offline --no-sync efny-imaging submit --dataset XY --scope rest \
    --stage xcpd --subjects "$batch/subjects.txt"
```

XCP-D 使用 26.0.2、36P、0.01–0.1 Hz 二阶滤波、6 BPM 低通头动滤波、FD 阈值 0，
三个 4S 图谱（156、256、456 分区），每被试 1 核、OMP 1 线程。数值审计和入口测试共 28 项，27 项通过，1 项环境专用测试跳过。

发布作业 `15644680` 和提交控制作业 `15644681` 均 COMPLETED、0:0。逐人复核 134 份上游完成标记，
均引用本次 25.2.7 发布及其原始 fMRIPrep 完成时间。逐 run 审计共 402 行，402 个 run 的 FD 列有更新，
45 个 run 的异常帧数量变化。TSV／JSON 共替换 804 个文件，原始文件及 134 份原完成标记的压缩备份为
`outputs/logs/neuroimaging/fmriprep/XY/rest/confounds_refresh_15644680/original_confounds_and_records.tar.gz`，
同目录有 `confounds_audit.csv` 与 `refresh.json`。

134 份静息态 XCP-D 提交回执均与冻结名单一一匹配，作业号 `15644682` 至 `15644815`。
北京时间 09:46:09 全部在运行。输出归属 `data/interim/neuroimaging/xcpd/XY/rest/`，
日志与逐人回执归属 `outputs/logs/neuroimaging/xcpd/XY/rest/`。本批提交仅到静息态 XCP-D。

## 实际存储位置

集群项目根路径为 `/ibmgpfs/cuizaixu_lab/xuhaoshu/projects/efny-pipeline`。
登录节点 `df -PT` 显示该路径的文件系统类型为 gpfs，挂载点为 `/ibmgpfs`。
从静息态／任务态 fMRIPrep 和静息态 XCP-D 的 Singularity 作业日志核实如下项目相对路径。

| 作业 | 容器输出 /output | 容器工作目录 /wd |
| --- | --- | --- |
| 静息态 fMRIPrep | `data/interim/neuroimaging/fmriprep/XY/rest/` | `data/interim/neuroimaging/fmriprep/XY/work/<subject>/` |
| 任务态 fMRIPrep | `data/interim/neuroimaging/fmriprep/XY/task/` | `data/interim/neuroimaging/fmriprep/XY/work_task/<subject>/` |
| 静息态 XCP-D | `data/interim/neuroimaging/xcpd/XY/rest/` | `data/interim/neuroimaging/xcpd/XY/work/<subject>/` |

fMRIPrep 的容器 `/BIDS` 只读挂载 `/ibmgpfs/cuizaixu_lab/Public_Data/EFNY/XY/BIDS`；
XCP-D 的 `/fmriprep` 只读挂载静息态 fMRIPrep 正式输出。
共享重建目录为 `data/interim/neuroimaging/freesurfer/XY/`。
作业日志在 `outputs/logs/neuroimaging/<module>/XY/<scope>/`，容器 `/tmp` 在
`temp/neuroimaging/<module>/XY/<scope>/<subject>/<job_id>/`。这几类目录均在 GPFS 上。
本批 25.2.7 重算曾在私有 NFS `/home` 下暂存，正式归档、备份与发布均在上述项目 GPFS 路径下。

按用户随后要求加快清理，09:59 将剩余 22 个被试目录冻结为清单，提交作业数组 `15644824`
（每元素 1 核、最多同时运行 16 个），依赖 `afterany:15644616`。确认数组获受理后结束原清理作业，
后继作业才启动。逐被试复查路径与完成标记，删除范围仍限原静息态重启缓存目录。
原命令、两代清理脚本、剩余名单和逐项 Slurm 日志均归档于上述批次目录的 `cleanup/`。

10:01:15 核对后继清理 22/22 个作业均为 COMPLETED / 0:0。静息态
`data/interim/neuroimaging/fmriprep/XY/work/` 目录保留，目录内条目数为 0。
09:48 已在 134 份 XCP-D 日志中逐人看到工作流开始执行，10:01 时仍有 134 项运行中。
