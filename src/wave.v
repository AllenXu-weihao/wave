// ============================================================
// 波形发生器顶层模块（DDS 版 - 增强型）
// 波形索引：0~5 原有波形，6=500kHz锯齿波，7=4kHz三角波
// ============================================================

module wave_gen_top (
    input  wire        sys_clk,       // 25MHz 外部晶振
    input  wire        sys_rst_n,     // 复位（低有效）
    output wire        dac_clk,       // → MS9714 CLOCK
    output reg  [13:0] dac_data       // → MS9714 D[13:0] (改为 reg 以便处理组合逻辑)
);

// -----------------------------------------------------------
// 1. 波形选择配置
//    WAVE_SEL: 0~5 为原有波形，6=500kHz锯齿波，7=4kHz三角波
// -----------------------------------------------------------
parameter WAVE_SEL = 0;  // ← 改这里切换波形 (0~7)

reg [31:0] phase_step;

// 原有波形的 FTW 保持不变
always @(*) begin
    case (WAVE_SEL)
        3'd0: phase_step = 32'h000FFFE1;  // mywave  14648 Hz     对
        3'd1: phase_step = 32'h00037784;  // 波形1    3174 Hz      对
        3'd2: phase_step = 32'h000037ED;  // 波形2     200 Hz      对
        3'd3: phase_step = 32'h000FFFE1;  // 波形3   14648 Hz      对
        3'd4: phase_step = 32'h00070C1C;  // 波形4    6452 Hz     对
        3'd5: phase_step = 32'h00008B1C;  // 波形5    497.5 Hz    对
        3'd6: phase_step = 32'h02222222;  // 【新增】锯齿波 500kHz (60MHz/120)     对
        3'd7: phase_step = 32'h00045E7B;  // 【新增】三角波 4kHz (2048点, 250us周期)    对
        default: phase_step = 32'h00037784; 
    endcase
end

// -----------------------------------------------------------
// 2. PLL 时钟倍频 (25MHz -> 60MHz)
// -----------------------------------------------------------
wire pll_clk;

Gowin_rPLL u_rPLL (
    .clkin  (sys_clk),
    .clkout (pll_clk)
);

// -----------------------------------------------------------
// 3. DDS 核心：相位累加器 (所有波形共用一个累加器)
// -----------------------------------------------------------
reg [31:0] phase_acc;

always @(posedge pll_clk or negedge sys_rst_n) begin
    if (!sys_rst_n)
        phase_acc <= 32'd0;
    else
        phase_acc <= phase_acc + phase_step;
end

// ROM 地址提取 (高 11 位，用于查表波形)
wire [10:0] rom_addr = phase_acc[31:21];

// -----------------------------------------------------------
// 4. 波形数据源实例化
// -----------------------------------------------------------

// --- 原有 6 个 ROM 实例 (保持不变) ---
wire [13:0] prom_dout, wave1_dout, wave2_dout, wave3_dout, wave4_dout, wave5_dout, wave6_dout;

wave_pROM u_wave_prom (.dout(prom_dout), .clk(pll_clk), .oce(1'b1), .ce(1'b1), .reset(1'b0), .ad(rom_addr));
wave1_pROM u_wave1_prom (.dout(wave1_dout), .clk(pll_clk), .oce(1'b1), .ce(1'b1), .reset(1'b0), .ad(rom_addr));
wave2_pROM u_wave2_prom (.dout(wave2_dout), .clk(pll_clk), .oce(1'b1), .ce(1'b1), .reset(1'b0), .ad(rom_addr));
wave3_pROM u_wave3_prom (.dout(wave3_dout), .clk(pll_clk), .oce(1'b1), .ce(1'b1), .reset(1'b0), .ad(rom_addr));
wave4_pROM u_wave4_prom (.dout(wave4_dout), .clk(pll_clk), .oce(1'b1), .ce(1'b1), .reset(1'b0), .ad(rom_addr));
wave5_pROM u_wave5_prom (.dout(wave5_dout), .clk(pll_clk), .oce(1'b1), .ce(1'b1), .reset(1'b0), .ad(rom_addr));
wave6_pROM u_wave6_prom (.dout(wave6_dout), .clk(pll_clk), .oce(1'b1), .ce(1'b1), .reset(1'b0), .ad(rom_addr));  // 4kHz三角波

// --- 【新增】锯齿波生成逻辑 ---
// 原理：锯齿波是线性的，其幅值直接等于相位的高位。
// 取 phase_acc 的高 14 位直接作为 DAC 数据，无需查 ROM，精度极高。
wire [13:0] sawtooth_data;
assign sawtooth_data = phase_acc[31:18]; // 32-14=18，取高14位

// -----------------------------------------------------------
// 5. 输出多路选择器 (MUX)
// -----------------------------------------------------------
always @(*) begin
    case (WAVE_SEL)
        3'd0: dac_data = prom_dout;
        3'd1: dac_data = wave1_dout;
        3'd2: dac_data = wave2_dout;
        3'd3: dac_data = wave3_dout;
        3'd4: dac_data = wave4_dout;
        3'd5: dac_data = wave5_dout;
        3'd6: dac_data = sawtooth_data; // 【新增】直接输出计算出的锯齿波
        3'd7: dac_data = wave6_dout;     // 【新增】4kHz三角波 (PROM查表)
        default: dac_data = wave1_dout;
    endcase
end

// DAC 时钟直连
assign dac_clk = pll_clk;

endmodule