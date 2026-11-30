# 湘雅三名被试的 fMRIPrep 补跑

原静息态数组 `15626286` 的索引 0、1、2 同时启动，在初始化共享 FreeSurfer 模板时分别报告目录已存在或非空。三项作业均失败，对应的任务态数组 `15626287` 同索引作业因依赖失效被取消。补跑沿用原批次的 BIDS 清单、STC 配置、工作缓存和逐被试完成检查。

在 fMRIPrep 25.2.5 镜像内以只读方式挂载湘雅 FreeSurfer 目录，确认 `/freesurfer/fsaverage` 与镜像自带的 `/opt/freesurfer/subjects/fsaverage` 指向同一目录，并核实两种分辨率的 brain.mgz、双侧 white、pial 和 aparc.annot 均非空。

集群项目根目录为 `/ibmgpfs/cuizaixu_lab/xuhaoshu/projects/efny-pipeline`，运行代码为 `759ffac159caaed1356dade5af3cc7fef5b8b759`，提交前集群工作区干净。输入为 `/ibmgpfs/cuizaixu_lab/Public_Data/EFNY/XY/BIDS`。配置为 `configs/neuroimaging_stc.json`，两个阶段均使用 `q_fat_c`、`high_c` 和每人 6 核。预处理输出写入 `data/interim/neuroimaging/fmriprep/XY/{rest,task}/`，共享重建写入 `data/interim/neuroimaging/freesurfer/XY/`。

11 月 30 日 15:40（北京时间）通过现有 `imaging.pipeline.submit` 提交两个三人数组；任务态通过 `rest_receipt` 引用本次静息态回执。提交前已核对原作业状态、已有提交回执、完成记录、运行锁和输入清单。新数组两份冻结名单逐行一致，调度器显示任务态依赖为 `aftercorr:15629360_*`。

| 被试 | 静息态与 FreeSurfer 作业 | 15:41 静息态状态 | 任务态作业 | 15:41 任务态状态 |
| --- | --- | --- | --- | --- |
| sub-XY202401240104 | 15629360_0 | 运行中，fat15 | 15629361_0 | 等待对应静息态 |
| sub-XY202401290105 | 15629360_1 | 运行中，fat18 | 15629361_1 | 等待对应静息态 |
| sub-XY202401310106 | 15629360_2 | 等待资源 | 15629361_2 | 等待对应静息态 |

含完整 sbatch 命令的集群回执位于 `outputs/logs/neuroimaging/fmriprep/XY/rest/submitted_20261130T074053973346.csv` 和 `outputs/logs/neuroimaging/fmriprep/XY/task/submitted_20261130T074054380289.csv`。本次记录覆盖补交和依赖核对，完成状态以后续逐被试结果记录为准。
