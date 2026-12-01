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
