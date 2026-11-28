# 湘雅预处理范围

2026-11-28 核对仓库后，按用户要求，本轮湘雅预处理先跳过任务态 XCP-D。保留 FreeSurfer、静息态与任务态 fMRIPrep，以及静息态 XCP-D，沿用清华主分析相应参数。

仓库中的 `src/imaging/background.py` 从 `task_xcpd.confounds_dir` 读取并核验逐 run 的任务协变量 TSV 和 JSON。清华[任务态流程说明](../task_background_fc.md)记录这些文件由外部 `build_task_confounds.py` 1.4.0 生成。当前仓库未收录从 events 生成这些 HRF 任务回归量的脚本。本次仅确认运行范围，未提交作业。
