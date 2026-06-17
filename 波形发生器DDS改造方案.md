---
title: "波形发生器 DDS 改造方案"
date: 2026-06-02
tags: [FPGA, MS9714, DAC, DDS, 波形发生器, Verilog]
status: draft
---

# 波形发生器 DDS 改造方案

> [!abstract] 核心改造
> 用 DDS 相位累加器替代整数分频器，实现任意精度频率输出。
> 同步修正 .mi 数据（去直流），使波形最低点从 250mV 归零到 0V。

---

## 1. DDS 原理详解

### 1.1 为什么需要 DDS？

旧方案用整数分频器，频率公式：

$$f_{out} = \frac{60\text{MHz}}{4096 \times M}$$

M 必须是整数。波形1 的 M = 4.615（非整数），取 M=6 时频率偏差 **-23%**。

DDS 用相位累加器替代整数分频，频率由 **phase_step** 控制，精度取决于累加器位宽（32-bit），频率误差 < **0.001%**。

---

### 1.2 DDS 三大核心量

#### phase_acc（相位累加器）—— "当前走到圆上的哪个位置"

| 属性 | 说明 |
|------|------|
| 位宽 | 32 bit |
| 物理意义 | 当前相位角，映射到 $[0, 2\pi)$ |
| 范围 | $0 \sim 2^{32}-1$，溢出时自动回零（一个完整周期）|
| 每个时钟 | `phase_acc <= phase_acc + phase_step` |

**类比**：想象一个时钟表盘，表盘上有 $2^{32}$ 个刻度。`phase_acc` 就是指针当前指向的刻度号。指针每收到一个时钟脉冲就前进 `phase_step` 个刻度。走完一圈（$2^{32}$ 个刻度）= 波形走完一个完整周期。

$$\text{phase\_acc} = \frac{\text{当前相位角}}{2\pi} \times 2^{32}$$

当 `phase_acc` 从 $2^{32}-1$ 跳回 0 时，就是相位从 $2\pi$ 回到 0——**波形的一个新周期开始了**。

---

#### phase_step（相位步进）—— "每个时钟走多少刻度"

| 属性 | 说明 |
|------|------|
| 位宽 | 32 bit |
| 物理意义 | 每个时钟周期相位前进的量 |
| 决定因素 | 目标频率 $f_{out}$、时钟频率 $f_{clk}$、累加器位宽 $N$ |

$$\text{phase\_step} = \text{round}\left(\frac{f_{out} \times 2^{N}}{f_{clk}}\right)$$

**推导**：

1. 一个完整周期 = 相位走完 $2^{32}$ 刻度
2. 每个时钟走 `phase_step` 刻度
3. 走完一圈需要 $N_{clk} = \frac{2^{32}}{\text{phase\_step}}$ 个时钟
4. 每个时钟耗时 $\frac{1}{f_{clk}}$
5. 一个周期耗时 $T = \frac{2^{32}}{\text{phase\_step}} \times \frac{1}{f_{clk}}$
6. 频率 $f_{out} = \frac{1}{T} = \frac{\text{phase\_step} \times f_{clk}}{2^{32}}$

**反推 phase_step**：

$$\text{phase\_step} = \frac{f_{out} \times 2^{32}}{f_{clk}}$$

**数值举例（波形1，目标 3174 Hz）**：

$$\text{phase\_step} = \frac{3174 \times 2^{32}}{60 \times 10^{6}} = \frac{3174 \times 4294967296}{60000000} \approx 227203.77 \approx 227204$$

实际输出频率：$f = \frac{227204 \times 60\text{M}}{2^{32}} = 3174.003\text{Hz}$，误差 **0.0001%**。

---

#### rom_addr（ROM 地址）—— "查表的页码"

| 属性 | 说明 |
|------|------|
| 位宽 | 12 bit |
| 来源 | `phase_acc[31:20]`（取高 12 位）|
| 范围 | $0 \sim 4095$（正好是 ROM 的 4096 个地址）|

### 1.3 为什么 ROM 地址直接取 phase_acc 的高 12 位？

**关键理解：phase_acc 的 32 位是一个整体，它编码了整个相位空间。**

```
phase_acc (32 bit):
┌──────────────────────────┬─────────────────────────┐
│   高 12 位 [31:20]       │    低 20 位 [19:0]       │
│   → ROM 地址 (整数页)    │    → 页内偏移 (小数部分)  │
└──────────────────────────┴─────────────────────────┘
```

**类比**：把 phase_acc 想象成一个 **32 位定点数**，小数点在第 20 位和第 19 位之间：

```
phase_acc = AAAA_AAAA_AAAA . aaaa_aaaa_aaaa_aaaa_aaaa
             ↑ 高12位=整数    ↑ 低20位=小数
             → ROM地址         → 被截断(相位截断)
```

- **整数部分**（高 12 位）：决定你当前在 ROM 的哪个条目 → **rom_addr**
- **小数部分**（低 20 位）：表示你在这个条目和下一个条目之间的**精确位置**

#### 为什么 12 位正好够？

因为 ROM 有 $4096 = 2^{12}$ 个条目。一个完整的相位周期 $[0, 2\pi)$ 被均匀分成 4096 份，每份对应 ROM 中的一个波形数据点。

- `phase_acc = 0` → rom_addr = 0 → 波形第 0 个采样点
- `phase_acc = 2^{20}` → rom_addr = 1 → 波形第 1 个采样点
- `phase_acc = k × 2^{20}` → rom_addr = k → 波形第 k 个采样点
- `phase_acc = 4095 × 2^{20}` → rom_addr = 4095 → 波形最后一个采样点
- `phase_acc = 4096 × 2^{20} = 2^{32}` → 溢出回 0 → 新周期开始

#### 低 20 位去哪了？（相位截断）

低 20 位被**直接丢弃**，这就是所谓的 **相位截断（Phase Truncation）**。

- 它代表两个相邻 ROM 条目之间的"亚采样点"位置
- 丢弃它意味着我们只能输出 ROM 中已有的 4096 个离散值，不能"插值"出中间值
- 这会引入**相位截断杂散（Spur）**，但在我们的应用中：
  - 4096 点已足够细腻，杂散幅度极小
  - DAC 输出端有 R_LOAD + 寄生电容的低通滤波效应，自然衰减高频杂散
  - **对波形质量无实质影响**

> [!tip] 如果要更高精度
> 可以用低 20 位做**线性插值**：`dac_data = ROM[addr] + (ROM[addr+1] - ROM[addr]) × frac`，但需要额外乘法器，GW1NZ-1 资源有限，不推荐。

### 1.4 DDS 全流程一图流

```
               phase_step[31:0]
                    │
                    ▼
    ┌───────────────────────────────┐
    │     相位累加器 (32-bit Adder)  │
    │  phase_acc <= phase_acc       │  ←─ pll_clk 上升沿触发
    │              + phase_step     │
    └──────────────┬────────────────┘
                   │
           phase_acc[31:0]
                   │
         ┌────────┴────────┐
         │                 │
    phase_acc[31:20]   phase_acc[19:0]   ← 低20位截断丢弃
    (高12位=整数页)    (小数部分)
         │
         ▼
    rom_addr[11:0]          ┌─────────────────────────┐
    (0 ~ 4095)              │  pROM IP 核 (GUI 配置)   │
         └─────────────────►│  4096×14bit 只读存储器    │
                           │  加载 .mi 波形数据文件     │
                           └────────────┬──────────────┘
                                        │
                                   dac_data[13:0]
                                        │
                                        ▼
                                 ┌──────────────┐
                           pll_clk│   MS9714 DAC  │
                          ───────►│  dac_clk      │
                                  └──────────────┘
```

### 1.5 各波形 DDS 参数

| WAVE_SEL | 波形 | 目标频率 | phase_step (dec) | phase_step (hex) | 实际频率 | 误差 |
|----------|------|---------|-----------------|-----------------|---------|------|
| 0 | mywave | 14,648 Hz | 1,048,545 | 0x000FFFE1 | 14,648.00 Hz | 0.0000% |
| 1 | 波形1 | **3,174 Hz** | **227,204** | **0x00037784** | **3,174.00 Hz** | **0.0001%** |
| 2 | 波形2 | 813 Hz | 58,197 | 0x0000E355 | 813.00 Hz | 0.0003% |
| 3 | 波形3 | 14,648 Hz | 1,048,545 | 0x000FFFE1 | 14,648.00 Hz | 0.0000% |
| 4 | 波形4 | 6,452 Hz | 461,852 | 0x00070C1C | 6,452.00 Hz | 0.0000% |
| 5 | 波形5 | 497.5 Hz | 35,612 | 0x00008B1C | 497.49 Hz | 0.0012% |

---

## 2. Verilog 代码

### 2.1 完整顶层模块

```verilog
// ============================================================
// 波形发生器顶层模块（DDS 版）
// WAVE_SEL 切换波形：0=mywave  1=波形1  2=波形2  3=波形3  4=波形4  5=波形5
// DDS 相位累加器替代分频器，实现任意精度频率输出
// ============================================================

module wave_gen_top (
    input  wire        sys_clk,       // 25MHz 外部晶振
    input  wire        sys_rst_n,     // 复位（低有效）
    output wire        dac_clk,       // → MS9714 CLOCK
    output wire [13:0] dac_data       // → MS9714 D[13:0]
);

// -----------------------------------------------------------
// 波形选择 & DDS phase_step 查表
//   修改 WAVE_SEL 即可切换波形，phase_step 自动联动
// -----------------------------------------------------------
parameter WAVE_SEL = 1;  // ← 改这里切换波形 0~5

reg [31:0] phase_step;

always @(*) begin
    case (WAVE_SEL)
        3'd0: phase_step = 32'h000FFFE1;  // mywave  14648 Hz
        3'd1: phase_step = 32'h00037784;  // 波形1    3174 Hz
        3'd2: phase_step = 32'h0000E355;  // 波形2     813 Hz
        3'd3: phase_step = 32'h000FFFE1;  // 波形3   14648 Hz
        3'd4: phase_step = 32'h00070C1C;  // 波形4    6452 Hz
        3'd5: phase_step = 32'h00008B1C;  // 波形5    497.5 Hz
        default: phase_step = 32'h00037784;
    endcase
end

// -----------------------------------------------------------
// 【GUI 操作】rPLL IP 核：25MHz → 60MHz
//   Gowin EDA → Tools → IP Core Generator → Clock → rPLL
//   clkin = 25MHz, clkout = 60MHz
//   生成后例化名: Gowin_rPLL
// -----------------------------------------------------------
wire pll_clk;

Gowin_rPLL u_rPLL (
    .clkin  (sys_clk),    // 输入: 25MHz 晶振
    .clkout (pll_clk)     // 输出: 60MHz
);

// -----------------------------------------------------------
// DDS 相位累加器（32-bit）
// -----------------------------------------------------------
reg [31:0] phase_acc;

always @(posedge pll_clk or negedge sys_rst_n) begin
    if (!sys_rst_n)
        phase_acc <= 32'd0;
    else
        phase_acc <= phase_acc + phase_step;
end

// ROM 地址 = 相位累加器高 12 位
wire [11:0] rom_addr = phase_acc[31:20];

// -----------------------------------------------------------
// dac_clk 直连 pll_clk（DDS 无需分频）
// -----------------------------------------------------------
assign dac_clk = pll_clk;

// -----------------------------------------------------------
// 【GUI 操作】6 个 pROM IP 核
//   Gowin EDA → Tools → IP Core Generator → Memory → Block RAM → pROM
//   每个配置: 4096深度 × 14位宽, 加载对应 .mi 文件
//
//   IP名称          → 加载 .mi 文件        → 例化名
//   wave_prom       → mywave_4096.mi       → u_wave_prom
//   wave1_pROM      → wave1_4096.mi        → u_wave1_prom
//   wave2_pROM      → wave2_4096.mi        → u_wave2_prom
//   wave3_pROM      → wave3_4096.mi        → u_wave3_prom
//   wave4_pROM      → wave4_4096.mi        → u_wave4_prom
//   wave5_pROM      → wave5_4096.mi        → u_wave5_prom
// -----------------------------------------------------------

// PROM #0: mywave
wire [13:0] prom_dout;
wave_prom u_wave_prom (
    .clk   (pll_clk),
    .reset (1'b0),
    .oce   (1'b1),
    .ce    (1'b1),
    .ad    (rom_addr),
    .dout  (prom_dout)
);

// PROM #1: 波形1
wire [13:0] wave1_dout;
wave1_pROM u_wave1_prom (
    .dout  (wave1_dout),
    .clk   (pll_clk),
    .reset (1'b0),
    .oce   (1'b1),
    .ce    (1'b1),
    .ad    (rom_addr)
);

// PROM #2: 波形2
wire [13:0] wave2_dout;
wave2_pROM u_wave2_prom (
    .dout  (wave2_dout),
    .clk   (pll_clk),
    .reset (1'b0),
    .oce   (1'b1),
    .ce    (1'b1),
    .ad    (rom_addr)
);

// PROM #3: 波形3
wire [13:0] wave3_dout;
wave3_pROM u_wave3_prom (
    .dout  (wave3_dout),
    .clk   (pll_clk),
    .reset (1'b0),
    .oce   (1'b1),
    .ce    (1'b1),
    .ad    (rom_addr)
);

// PROM #4: 波形4
wire [13:0] wave4_dout;
wave4_pROM u_wave4_prom (
    .dout  (wave4_dout),
    .clk   (pll_clk),
    .reset (1'b0),
    .oce   (1'b1),
    .ce    (1'b1),
    .ad    (rom_addr)
);

// PROM #5: 波形5
wire [13:0] wave5_dout;
wave5_pROM u_wave5_prom (
    .dout  (wave5_dout),
    .clk   (pll_clk),
    .reset (1'b0),
    .oce   (1'b1),
    .ce    (1'b1),
    .ad    (rom_addr)
);

// -----------------------------------------------------------
// 输出 MUX：根据 WAVE_SEL 选择波形
// -----------------------------------------------------------
assign dac_data = (WAVE_SEL == 3'd0) ? prom_dout  :
                  (WAVE_SEL == 3'd1) ? wave1_dout :
                  (WAVE_SEL == 3'd2) ? wave2_dout :
                  (WAVE_SEL == 3'd3) ? wave3_dout :
                  (WAVE_SEL == 3'd4) ? wave4_dout : wave5_dout;

endmodule
```

### 2.2 IP 核 GUI 配置详解

#### rPLL IP 核

> [!example] Gowin EDA 操作路径
> **Tools → IP Core Generator → Clock → rPLL**

| 配置项 | 值 |
|--------|-----|
| IP 名称 | `Gowin_rPLL` |
| clkin | 25 MHz |
| clkout | 60 MHz |
| 其他引脚 | 默认 |

**生成的例化模板：**

```verilog
Gowin_rPLL u_rPLL (
    .clkin  (sys_clk),    // input  wire, 25MHz 晶振输入
    .clkout (pll_clk)     // output wire, 60MHz PLL 输出
);
```

> [!warning] 注意
> rPLL IP 核生成后会自动产生 `Gowin_rPLL.v` 文件，**不要手动修改**。
> 如果改了 IP 配置，需要重新生成并替换。

---

#### pROM IP 核（×6，每个波形一个）

> [!example] Gowin EDA 操作路径
> **Tools → IP Core Generator → Memory → Block RAM → pROM**

| 配置项 | 值 |
|--------|-----|
| 深度 (Address Depth) | 4096 |
| 位宽 (Data Width) | 14 |
| 初始化文件 | 对应的 `.mi` 文件（Binary 格式）|

**6 个 pROM 实例配置：**

| IP 名称 | 初始化 .mi 文件 | 例化名 |
|---------|---------------|--------|
| `wave_prom` | `mywave_4096.mi` | `u_wave_prom` |
| `wave1_pROM` | `wave1_4096.mi` | `u_wave1_prom` |
| `wave2_pROM` | `wave2_4096.mi` | `u_wave2_prom` |
| `wave3_pROM` | `wave3_4096.mi` | `u_wave3_prom` |
| `wave4_pROM` | `wave4_4096.mi` | `u_wave4_prom` |
| `wave5_pROM` | `wave5_4096.mi` | `u_wave5_prom` |

**每个 pROM 生成的例化模板（以 wave1 为例）：**

```verilog
wave1_pROM u_wave1_prom (
    .dout  (wave1_dout),  // output [13:0], ROM 数据输出
    .clk   (pll_clk),     // input  wire,  60MHz 时钟
    .reset (1'b0),        // input  wire,  复位（不用，接地）
    .oce   (1'b1),        // input  wire,  输出使能（常开）
    .ce    (1'b1),        // input  wire,  芯片使能（常开）
    .ad    (rom_addr)     // input  [11:0], ROM 地址（0~4095）
);
```

> [!warning] .mi 文件更新后
> 修改了 .mi 数据后，需要在 Gowin EDA 中**重新配置 pROM IP**（重新加载 .mi 文件），否则烧录的仍是旧数据。
> 操作：双击 IP 核 → 重新选择 .mi 文件 → Generate → 重新综合。

---

### 2.3 旧方案 vs 新方案代码对比

| 模块 | 旧方案（分频器） | 新方案（DDS） |
|------|----------------|--------------|
| M 值查表 | `M = (WAVE_SEL==1) ? 18 : ...` | **删除** |
| phase_step 查表 | 无 | `phase_step = (WAVE_SEL==1) ? 32'h00037784 : ...` |
| 分频器 | `div_cnt` + `dac_clk_reg` 往返翻转 | **删除** |
| 地址计数器 | `addr_cnt` 每次加 1 | **删除** |
| 相位累加器 | 无 | `phase_acc <= phase_acc + phase_step` |
| ROM 地址 | `addr_cnt[11:0]` | `phase_acc[31:20]` |
| dac_clk | 分频输出（非 60MHz） | **直连 pll_clk** |
| 频率精度 | 受整数 M 限制 | **< 0.001%** |

---

## 附录：相关文件

- `[[输出波形振幅问题分析]]` — 振幅硬件限制分析
- `[[DAC芯片说明书.pdf]]` — MS9714 数据手册
- `D:\Gowin_proj\wave\src\wave.v` — 当前顶层文件（待替换）
- `D:\Gowin_proj\wave\src\wave1~5_4096.mi` — 已去直流修正的数据文件
