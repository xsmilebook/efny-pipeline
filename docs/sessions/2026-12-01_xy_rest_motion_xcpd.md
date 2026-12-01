# 湘雅静息态头动修正与 XCP-D

输入为集群项目下的 STC `data/interim/neuroimaging/fmriprep/XY/rest/`，原 BIDS 为
`/ibmgpfs/cuizaixu_lab/Public_Data/EFNY/XY/BIDS`。使用原静息态数组冻结的全体 134 人名单，
各 3 个 run；沿用 25.2.5 影像与逐被试完成记录。先在独立暂存目录使用 25.2.7 的
FSLMotionParams、ExpandModel、50 mm Power FD 以及 FD > 0.5 mm 或标准化 DVARS > 1.5 的异常帧规则重算。
静息态保留所有非头动列的原始文本表示。计算作业每人 3 核、容器内数值线程为 1。
