# Plan

## 2026-11-29 湘雅按清华方式执行的实施清单

本节细化 11 月 28 日方案。FreeSurfer 的生产作业就是每名被试的静息态 fMRIPrep；该被试的任务态 fMRIPrep 复用同一解剖重建。下列事项待实施。

1. [ ] **配置并冻结采集范围。** 在 `configs/neuroimaging_stc.json` 填入 `datasets.XY.bids_dir=/ibmgpfs/cuizaixu_lab/Public_Data/EFNY/XY/BIDS`。复用 `efny-imaging prepare --dataset XY --stage fmriprep`，分别指定 `--scope rest` 和 `--scope task`。task 通过 `--subjects` 传入有任务 BOLD 的名单。逐 run 与正式 BIDS 对账：rest 134 人／402 段；task 132 人／394 段（SST 132、nback 132、switch 130）。148、202 的 rest 保留，task 记为未采集。清单一次生成；后续试跑与补交仅在 submit 传子集。
2. [ ] **先验证一个被试的共享重建。** 建议选已有三种任务的 `sub-XY202508160283`。先单独提交 `run_fmriprep.sbatch` 的 rest 作业，使用 25.2.5、STC、91k、6 核／6 线程及 high_c。通过现有 rest 完成审计，核对 `data/interim/neuroimaging/freesurfer/XY/<subject>/` 的 `scripts/recon-all.done`、左右半球 white/pial 表面及 `mri/aseg.mgz`；首例也完成共享模板初始化。再提交该人的 `run_fmriprep_task.sbatch`，检查作业日志、两次实际挂载的宿主 FreeSurfer 路径、独立的 rest/task 衍生物及预期各 3 个 run。
3. [ ] **落实逐被试依赖。** 在 `src/imaging/pipeline.py` 的 XY task 提交前与 `start-container` 中，用同一被试的 rest 配置和 rest 清单读取已完成记录，并核验对应重建产物。在两个 fMRIPrep sbatch 中给同一 XY 被试共用一个写锁，覆盖直接 sbatch 或重试时 rest/task 同时启动的情况；沿用各 scope 原有日志和缓存。批量先提交其余 rest 被试，再按“有 task 采集 ∩ rest 已通过 ∩ 尚未提交或完成 task”的被试 ID 生成 task 提交名单。利用现有数组和冻结回执分批提交；两份名单长度不同，跨数组依赖不得按相同下标配对。记录失败者和失败阶段，只补交受影响项。
4. [ ] **接入两个 scope 的 25.2.7 头动修正。** 复用 `recompute_motion_25_2_7.sh` 的计算和 `refresh_thu_rest_confounds.py` 的逐 run 审计，按 dataset、scope 和冻结清单解析 XY HMC 变换、boldref、原 TSV/JSON。保留 THU 现有调用。按既有算法重建 24 个头动项、50 mm Power FD 及异常帧列。按被试／scope 分开暂存，逐 run 验证身份、帧数、非头动列；备份原件，成功发布整组修正文件后写入与本次上游完成记录关联的 `confounds_override`。部分失败可从备份恢复或重试，完成标记最后写。
5. [ ] **接入下游。** XY rest 的 XCP-D 在提交与容器启动时均核验本被试 rest 的修正记录；上游重跑后旧记录失效。复用 `run_xcpd.sbatch` 的 26.0.2、36P、原滤波、图谱、1 核／1 线程，验收去噪 CIFTI、三套图谱时序及帧数。task fMRIPrep 完成后，可独立使用已入库的 `build_task_confounds.py`、核对后的 XY PsychoPy 路径和实际逐 run StartTime 生成任务设计。任务设计失败仅记录到对应 run。XY 任务态 XCP-D 维持暂缓。
6. [ ] **验证、部署与验收。** 定向检验 rest 尚未通过、rest/task 名单错位、同被试并发、头动修正不完整和上游重跑后的拒绝路径；用 dry-run 核对参数、名单、挂载及批次。通过 Git 同步代码和 uv 环境后，按“首人闭环 → 余下批次”在 q_fat_c 执行。首人闭环包括 rest XCP-D 修正后产物和 task 头动修正。清单保留所有已采集 run 的处理状态与失败原因。预处理后按分析用途检查场图／配准、表面、头动、116 SST 时间轴、283 nback 事件等，给出逐 run 结论并按被试汇总。

## 2026-11-28 湘雅 BIDS 预处理方案

以清华 STC 主分析为参照，输入为 `/ibmgpfs/cuizaixu_lab/Public_Data/EFNY/XY/BIDS`。以下是待执行流程。

1. **冻结输入清单。** 将主配置的 `datasets.XY.bids_dir` 指向上述目录。rest 按实际采集的 134 人、402 个 run 准备；task 用有任务 BOLD 的 132 人名单，覆盖 SST 132、nback 132、switch 130 个 run。没有采集的任务单列。全部已采集 run 进入对应的影像预处理清单，场图、缺卷和事件时长标记留到处理后评估。
2. **FreeSurfer 和 fMRIPrep。** 使用清华主影像镜像 25.2.5，沿用 STC、输出空间、91k CIFTI、随机种子 42、`q_fat_c/high_c`、每人 6 核及 6/6 线程。先用 rest 入口完成每人的 FreeSurfer 重建；同一人的 task 入口随后复用 XY 重建目录。rest 和 task 分开保存衍生物及工作缓存。
3. **修正头动。** 在 rest 与 task 的 25.2.5 产物上，使用各自 run 的 HMC 变换和 boldref，按清华校正口径重建六个头动参数及其扩展项、50 mm Power FD 和相应异常帧列。适配 XY 的输入、输出和任务选择，使用已有 25.2.7 头动工具。修正前保留原始 confounds；逐 run 核验来源、帧数、非头动列和修正结果，记录版本。XCP-D 使用通过核验的修正版。
4. **静息态 XCP-D。** 沿用 26.0.2、36P、0.01–0.1 Hz、二阶滤波、dummy 0、平滑 0、FD 阈值 0、原三套 4S 图谱和 1/1 线程。先记录处理与产物验收结果。
5. **任务协变量。** 已将清华正式生成器 1.4.0 纳入 [任务协变量入口](scripts/neuroimaging/build_task_confounds.py)，项目版本 1.4.0+efny.1 增加 XY 目录身份识别。从原始 PsychoPy CSV 重建扫描触发相对时间、条件与持续时间，沿用 SPM canonical HRF、Nilearn 0.12.1、每个 run 的 TR、帧数和 fMRIPrep STC 后的 `StartTime`。执行与验证见[任务协变量说明](docs/task_background_fc.md#任务协变量生成)。XY 生成物写入其专属目录，逐 run 保留生成成功或失败及原因。该步骤独立于前述影像预处理；按上一轮范围，XY 任务态 XCP-D 暂缓，待生成器及其产物核验后再安排 36P 与任务效应的联合回归。
6. **预处理后决定 run 的分析用途。** 每个已采集 run 保留处理状态及失败原因；另按分析用途记录可用、待复核或排除及依据。结合 fMRIPrep 报告和影像评估畸变校正、配准、表面与头动；复核 10 段缺场图关联、35 段关联同向场图的 BOLD。对 116 号 SST 核对内部缺第 41 卷后的时间轴，对 283 号 nback 核对 14 条缺失时长的事件及实际模型。任务建模问题按任务分析用途判定，不据此预先删除影像或整名被试。

为 THU 的 STC task fMRI 增加 background FC 分支：沿用 rest 的 XCP-D 设置，将 36P 与任务效应联合回归，按 SST、n-back、switch 分开保存残差时序与 FC。2026-10-28 用户授权检查更新文件并实现代码；入口和输入限制见 [使用说明](docs/task_background_fc.md)，原规划依据保留在 [修改方案](docs/task_background_fc_plan.md)。

## Scope

2026-11-01 新授权：用用户指定的 25.2.7 重算脚本修复全部 THU task 的头动 confounds，核验并备份覆盖，再删除旧 task XCP-D 结果和缓存，按原参数重新试跑及提交。此前的 1,507-run 完成状态属于修复前版本。本次执行记录见 `docs/sessions/2026-11-01_task_motion_refresh.md`。

- In: THU task 的协变量审计、XCP-D 自定义回归、显式 `task_background` 路径、逐 task/run FC、提交与完成审计。
- Out: 不修改外部 task 协变量或 fMRIPrep 影像，不重跑完整 fMRIPrep，不改变 rest 分析，不合并不同任务。2026-10-28 用户授权实际提交 XCP-D；2026-11-01 进一步授权备份后更新 task 头动 confounds 并重建其下游结果。

## Action items

[x] 以现有 task fMRIPrep 清单及完成记录为上游，实现独立 background 清单与逐 subject/task/run 审计；就绪／阻塞明确列出，不覆盖 fMRIPrep 清单。更新文件的交集为 1,507/1,522 个 run；实际运行范围仍待审核。

[x] 核对 custom TSV、JSON、BOLD、原始 fMRIPrep confounds 与 CIFTI 的身份、行数、TR、dummy 和 STC 时间参考；1.4.0 文件的 1,507 个现有 run 均通过完整 prepare（作业 15459635 COMPLETED、0:0），15 个缺失项保留。

[x] 在 `configs/neuroimaging_stc.json` 增加独立 `task_xcpd` 设置，记录只读 custom 根目录与 YAML 路径；新增 `configs/xcpd_36p_task_background.yml`，完整保留 26.0.2 内置 36P，增加匹配 `^task_.*$` 的任务 nuisance 项，不使用 `signal__` 前缀。

[x] 在 `src/imaging/config.py` 中区分 task fMRIPrep 输入路径与 background 下游路径；按 `task_background/<task>/` 隔离 XCP-D、FC、日志、表格和临时目录，按 `work_task_background/<task>/<subject>/` 隔离缓存；同步登记 `ARCHITECTURE.md`，保持现有 rest/task fMRIPrep 路径及完成记录有效。

[x] 新增 `scripts/neuroimaging/run_xcpd_task_background.sbatch`；在 sbatch 内显式保留 rest 的完整 XCP-D 命令，并添加只读挂载、`--datasets custom=...`、自定义 YAML、单任务选择及精确 run 过滤；在 `src/imaging/pipeline.py` 中补充 task XCP-D 路由、按 subject×task 提交与审计，避免现有 task 路由误指向 fMRIPrep。

[x] 实现按 task/run 保存三套 4S 图谱的残差 ptseries、Pearson r 与 Fisher z；新增 `background_fc` 入口，保留 ROI 标签顺序、对角线约定与来源记录；提供逐 task/run 头动描述，不直接套用 rest 的至少两个合格 run 规则或自动生成跨任务总 FC。

[x] 扩展科学定向合成验证与模拟容器命令验证；真实试跑的 24 个 run×atlas 组合通过滤波后联合设计投影门槛，最大归一化内积约 1.07e-6，低于 1e-5。滤波后秩已记录；名义自由度不等于自相关校正后的有效自由度。测试临时产物及清理受限项见 session。

[x] 更新 README、方法补充和 session，提交推送并在集群快进同步；在 `q_fat_c` 以 1 CPU 和 1/1 线程完成覆盖三个任务的真实试跑与残差验收后，按冻结清单提交批量。2026-10-29 唯一 nback 报告失败例复用缓存重提 15463759 成功，补充全批审计 15463760 成功；SST 562/562、nback 513/513、switch 432/432 全部通过。原失败记录和 15 个缺失输入保留，详细来源见当天恢复日志。独立 background_fc r／z 导出和头动描述尚未启动，不将 XCP-D 验收等同于这些独立阶段已完成。

## 2026-11-01 task motion refresh

- [x] 检查并保存指定原脚本，完成 task 适配及清理边界／运动数值检查测试；明确保留 rest、fMRIPrep 影像、BIDS 和 FreeSurfer。
- [x] 自行构建官方 fMRIPrep 25.2.7 镜像到自有 packages/singularity；15494322 COMPLETED、0:0，版本和 FSLMotionParams／FD／ExpandModel 等接口验证通过。
- [x] 单人 3 task 头动重算及审计（15494323／15494324）COMPLETED、0:0，帧数、24 项／FD、outlier 和非运动列检查通过。
- [x] 控制 15494325 成功提交其余 568 人（15494326–15494893），连同首人冻结 569 个成功提交回执；全量核验／替换 15494894 已设置 afterok 全部重算作业。
- [ ] 完整核验原 1,522 run 的运动修正和非运动列不变；全批计算仍在进行，尚未覆盖正式 confounds。
- [ ] 备份原 confounds／完成记录，原子替换并追加来源；归档日志，验证终态／锁／路径后清理旧 task XCP-D、work/temp 及独立 FC。
- [ ] 重新 prepare 并核对原 1,507-run 范围，完成真实 XCP-D 试跑、残差验收、全批重跑与最终对账。

## Open questions

- 输入覆盖：2026-10-28 再次更新后匹配 1,507/1,522 个 run、568/569 人，仍缺 15 个 run。已完成完整 prepare 和现有 1,507 个 run 的 XCP-D 验收；缺失 15 个 run 未提交。
- 时间参考：生成器已更新为 1.4.0，1,507 个 run 的 0.96／0.959 秒偏移均与对应 fMRIPrep StartTime 一致，完整审计通过后已进入真实试跑。代码不自动修正或忽略差异。
- QC／汇总：若后续需要筛选后的被试×任务 FC 或多 run 汇总，应先明确 task 的头动阈值、最低有效时长和汇总口径；本计划先保留逐 run 结果及描述指标。


## 2026-11-24 湘雅 DICOM 转 BIDS 方案

参考 [THU 当前入口](scripts/neuroimaging/dicom2bids_checked.m) 和 [湘雅原始数据审计](docs/xy_dicom_conversion_audit.md)。以一个湘雅原始采集目录为处理单位。目录内各 Study 的同类序列共同参与筛选，选中序列保留自己的 Study 来源。重扫优先保留数据最多的一次，同量时取最新。实现入口为 `scripts/neuroimaging/dicom2bids_XY.m`。

### 输入和影像选择

1. [x] 以本地 E:\brain-project\neuro-data\xiangya\raw 为输入。使用清单列出源目录和 BIDS 标签，按当前 134 个目录统一采用的 XY_日期_编号_缩写 格式解析。日期和编号共同标识记录，195 和 197 在不同日期出现时分别生成独立记录。适配 MRIdata、MRI_data、DICOM、多层包装和数字序列目录。由入口明确指定 NIfTI 工作目录和 BIDS 输出。源目录映射到相同目标标签时报告冲突。
2. [x] 递归读 DICOM 头，按 StudyInstanceUID 记录检查来源，按 SeriesInstanceUID 拆分序列，按 SOPInstanceUID 统计唯一影像实例。兼容一个目录混装多个序列、一个序列分散在多个目录。按 SeriesDescription 匹配已知协议。该字段缺失且 ProtocolName 明确匹配时记录来源。SeriesNumber 用于同 Study 内排序。定位像、扫描仪衍生扩散图、结构化报告和生理日志不进入本次影像 BIDS。
3. [x] 在同一输入目录内，T1w、T2w、各静息 run、SST、nback、switch 按类型分别筛选。T1w 优先在 NORM MPRAGE 中排序；缺少 NORM 时，在标记为 ORIGINAL 的原始 MPRAGE 中排序。识别依据为 ImageType 中的 NORM 标志或可确认 Prescan Normalize 的 Siemens 私有头信息。先取可比较的唯一文件数最多者，再取 DICOM 采集日期时间最新者。同一 Study 内采集时间相同且序号可明确排序时，可按 THU 用序号决胜。跨 Study 候选的序列时间缺失或并列时，按各自 Study 文件夹中的检查日期时间决胜，如 283 号的 20250816_092858 和 20250816_110356。仅采用能够对应该 Study 的时间字段。未编码明确时间的导出目录使用 DICOM StudyDate、StudyTime。时间来源冲突或最终仍并列时列为待复核。
4. [x] 静息按 rest1、rest2、rest3 各自选择。优先选择 180 帧，有多个 180 帧候选就在其中取最新。每个超过 180 帧的静息候选都报告采集记录、run、Series UID、实际帧数及是否入选。帧数按 BOLD 体积计算。如果没有 180，按本次确认的顺序取数据最多者，再取最新。SST、nback 和 switch 比较同类候选实际转换的体积数和采集时间。任务态不增加协议卷数门槛或额外卷数验收。174 号的 153 卷 SST 若为唯一候选，仍按流程转换。148、174、183、202 缺失的任务或扩散类型按实际情况记录。

### 功能场图、扩散和行为事件

5. [x] 沿用 THU 的功能场图逻辑。以选中 BOLD 的来源 Study 为配对范围。沿用 THU 以该 Study 中场图的最大文件数筛候选，分别在普通组和 _TASK 组内要求 AP、PA 数量平衡，再将两个方向按 SeriesNumber 排序配对。配对两侧均须早于该 BOLD。多个符合条件的配对中选结束序号最近的一对，同一配对可关联多个 BOLD。写 B0FieldIdentifier、IntendedFor 和 B0FieldSource。沿用 THU 的维度和共有元数据检查。完整配对通过其余检查但同极性时，按 THU 警告并保留关联。缺片、不成对、转换失败或无法确定唯一合格配对时，记录相关 BOLD 的场图缺失，继续转换 BOLD 及其他可用数据。该 BOLD 不写 B0FieldSource，场图的 IntendedFor 只列实际获得关联的 BOLD。
6. [x] 扩散沿用 THU。主 DWI 先按唯一实例数、再按时间选择。只在所选主 DWI 的同一来源 Study 内挑反向 b=0，随后沿用 THU 的关联、梯度文件存在性检查及报错逻辑。两个序列都未采集时跳过扩散。有反向 b=0 而无主 DWI，或所选主 DWI 的同 Study 缺少反向 b=0 时按 THU 报错。扩散不加湘雅专用检查。
7. [x] 按 THU 的任务名识别规则，在当前记录的 PSYCH 中查找 CSV。影像和 CSV 各自先比完整性、同量时再比时间。CSV 完整性按 THU 的 readtable 数据行数，时间取文件名中的日期时间。沿用 THU 的触发零点、事件字段和 trial 类型。无 CSV、并列无法决胜、或字段解析失败时，影像可保留并报告该任务未生成事件。保存各自选中的来源用于追溯。113 号的两段完整 nback 和两份完整 CSV 按本规则分别选择。

### 转换、输出和验收

8. [x] 将已选中 Series UID 的唯一实例分别送入 dcm2niix，用 UID 或独立转换目录隔离，防止相同 SeriesNumber 覆盖。输出沿用 THU 的 T1w、T2w、rest run、任务 BOLD、events.tsv、功能场图、主 DWI、梯度和扩散反向 b=0 的命名。核对目标冲突和影像／JSON 成对，保留源 Study/Series、选中依据和转换异常。使用短路径暂存该 UID 的唯一实例。采集单位及正式写出路径由清单和入口参数确定。
9. [ ] 定向验收 283、195、197、115、172、174、113、160、202。覆盖双 Study 时间排序与配对、同编号跨日期独立记录、静息超长候选报告、短扫描重启、跨 Study 等长重扫、短任务保留、重复 CSV、场图缺片和模态未采集。核对选中 UID、目标结构及关联，再决定试批范围。

### 待定或无法自动处理的情况

| 情况 | 拟处理方式 |
| --- | --- |
| 160 号静息场图缺片 | 一张切片是一个二维层面，64 层组成一卷三维图像。PA 的三卷分别有 64、6、24 层，AP 分别有 8、64、64 层。此前提取的是有全套 64 层的完整卷，PA 1 卷、AP 2 卷。这些恢复图的相位编码均为 j-，保留为审计证据，正式流程按整对规则处理。 |
| 实例数不可比或时间、序号仍无法决胜 | 普通切片、mosaic 和多帧表示的实例数含义不同。遇到混合编码时列出候选和格式。对 BOLD 取实际体积数比较。只有在序列时间及所属 Study 的日期时间均不能区分候选时才报告时间并列。 |
| 有 T1 但缺少可确认的 NORM | 使用原始 MPRAGE T1w，记录所选 UID。既有审计在 134 个目录中均检出普通与 NORM 同次重建。 |
