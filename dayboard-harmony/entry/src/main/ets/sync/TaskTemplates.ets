export interface TaskTemplateEntry {
  title: string;
  notes: string;
  priority: number;
}

export interface TaskTemplate {
  id: string;
  name: string;
  entries: TaskTemplateEntry[];
}

function builtIn(id: string, name: string, titles: string[]): TaskTemplate {
  return { id: 'builtin-' + id, name: name,
    entries: titles.map((title: string): TaskTemplateEntry => ({ title: title, notes: '', priority: 0 })) };
}

export const BUILT_IN_TASK_TEMPLATES: TaskTemplate[] = [
  builtIn('business-trip', '出差准备', [
    '确认出差行程、会面时间和地点',
    '预订交通和住宿',
    '准备证件、会议资料和充电设备',
    '确认报销要求并保存票据'
  ]),
  builtIn('weekly-review', '每周复盘', [
    '回顾本周目标和已完成事项',
    '记录做得好的事和遇到的阻碍',
    '整理未完成事项，决定改期或取消',
    '确定下周最重要的三件事'
  ]),
  builtIn('daily-work', '每日工作计划', [
    '查看今天的日程和到期待办',
    '选出今天必须完成的三项工作',
    '给最重要的工作留出一段专注时间',
    '下班前记录进展并安排未完成事项'
  ]),
  builtIn('meeting', '会议准备', [
    '明确会议目标和需要作出的决定',
    '确认参会人、时间和地点或会议链接',
    '准备议程和材料，提前发给参会人',
    '会后整理结论、负责人和截止日期'
  ]),
  builtIn('project-kickoff', '项目启动', [
    '写下项目目标、范围和交付物',
    '确认参与人及各自负责的事项',
    '列出里程碑和第一周要完成的任务',
    '记录主要风险并约好第一次进度检查'
  ]),
  builtIn('monthly-bills', '月度账单', [
    '汇总本月账单和各自的缴费日期',
    '核对已扣款、待支付和异常项目',
    '缴纳到期账单并保存凭证',
    '记录下月已知的大额支出'
  ]),
  builtIn('study', '学习计划', [
    '写下这次要掌握的知识点',
    '准备材料并安排学习时段',
    '完成练习并记录没弄懂的问题',
    '做一次自测，安排下次复习'
  ]),
  builtIn('interview', '面试准备', [
    '确认面试时间、形式和联系方式',
    '阅读岗位要求并准备相关经历',
    '练习自我介绍和典型问题',
    '准备提问并提前检查设备或路线'
  ]),
  builtIn('moving', '搬家准备', [
    '确认搬家日期并预约车辆或搬家公司',
    '按房间打包并标记箱内物品',
    '办理水电、网络和收件地址变更',
    '核对钥匙、押金和交接清单'
  ]),
  builtIn('groceries', '家庭采购', [
    '检查冰箱、食品柜和日用品库存',
    '按近期菜单列出生鲜和主食',
    '补上快用完的清洁和洗护用品',
    '合并重复项并确认各项数量'
  ])
];
