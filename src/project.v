/*
 * Copyright (c) 2026 Tin Nguyen
 * SPDX-License-Identifier: Apache-2.0
 *
 * CORDIC FM synthesizer and angle sensor for Tiny Tapeout.
 *
 * One bit-serial CORDIC unit is shared. In synth mode it runs twice per audio
 * sample: first for the FM modulator, then for the carrier whose phase it
 * shifts. In angle mode it runs in reverse to find the angle of an (X, Y)
 * vector. A bit-exact Python model lives in model/cordic_synth.py.
 *
 * Bit-serial means that x, y and z shift right by one bit per clock, LSB first,
 * while single-bit adders feed the results back in at the top. This takes 16
 * clocks per iteration, but needs no wide adders or barrel shifters.
 */

`default_nettype none

module tt_um_tinnguyen909_cordic_synth (
    input  wire [7:0] ui_in,    // Dedicated inputs
    output wire [7:0] uo_out,   // Dedicated outputs
    input  wire [7:0] uio_in,   // IOs: Input path
    output wire [7:0] uio_out,  // IOs: Output path
    output wire [7:0] uio_oe,   // IOs: Enable path (active high: 0=input, 1=output)
    input  wire       ena,      // always 1 when the design is powered, so you can ignore it
    input  wire       clk,      // clock
    input  wire       rst_n     // reset_n - low to reset
);

  // ---------------------------------------------------------------- inputs
  wire [3:0] note    = ui_in[3:0];
  wire [1:0] octave  = ui_in[5:4];
  wire       sustain = ui_in[7];
  wire [1:0] ratio   = uio_in[1:0];
  wire [1:0] depth   = uio_in[3:2];

  // Two-flop synchronizers; the third stage is for edge detection.
  reg [2:0] gate_s, load_x_s, load_y_s;
  reg [1:0] angle_s;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      gate_s   <= 0;
      load_x_s <= 0;
      load_y_s <= 0;
      angle_s  <= 0;
    end else begin
      gate_s   <= {gate_s[1:0], ui_in[6]};
      angle_s  <= {angle_s[0], uio_in[4]};
      load_x_s <= {load_x_s[1:0], uio_in[5]};
      load_y_s <= {load_y_s[1:0], uio_in[6]};
    end
  end
  reg  angle_mode;
  wire gate      = gate_s[1];
  wire gate_rise = gate_s[1] & ~gate_s[2];
  wire load_x    = angle_mode & load_x_s[1] & ~load_x_s[2];
  wire load_y    = angle_mode & load_y_s[1] & ~load_y_s[2];

  // ------------------------------------------------------------- sequencer
  // A sample is 32 slots of 16 clocks (48.8 kHz at 25 MHz). Clocks 0-13 of a
  // slot process one bit each; 14 and 15 prepare the next slot.
  //
  //   slot   synth mode                        angle mode
  //   30     z <= modulator angle
  //   31     x <= modulator size, y <= 0
  //   0-11   iterate
  //   14     z <= carrier angle
  //   15     x <= envelope, y <= 0             y <= Y, turn by 180 if X < 0
  //   16-27  iterate (phase steps in 16-17)    iterate
  //   28     capture sample, step envelope     capture angle, x <= X, stop
  //
  // The mode only changes at the end of slot 28, when nothing is in progress.
  reg [8:0] cnt;
  wire [4:0] slot = cnt[8:4];
  wire [3:0] k    = cnt[3:0];
  wire [3:0] iter = cnt[7:4];
  wire second     = cnt[8];

  wire shifting  = k < 4'd14;
  wire iterating = iter < 4'd12;
  wire set_angle = (iter == 4'd14);
  wire set_start = (iter == 4'd15);
  wire finish    = (slot == 5'd28);
  wire capture   = finish && k == 4'd14;
  wire parked    = finish && k == 4'd15;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      cnt        <= {5'd29, 4'd15};
      angle_mode <= 0;
    end else begin
      if (load_x) cnt <= {5'd28, 4'd0};
      else if (load_y) cnt <= {5'd15, 4'd0};
      else if (!(parked && angle_mode)) cnt <= cnt + 1'b1;
      if (parked) angle_mode <= angle_s[1];
    end
  end

  // ----------------------------------------------------- phase accumulator
  // Runs at half the note frequency so that a 3.5x modulator stays continuous.
  // It is read and updated by rotating it, always by 20 places in total.
  reg [13:0] inc_top;
  always @(*) begin
    case (note)
      4'd0:  inc_top = 14'd5618;   // C5, 523.25 Hz
      4'd1:  inc_top = 14'd5952;
      4'd2:  inc_top = 14'd6306;
      4'd3:  inc_top = 14'd6681;
      4'd4:  inc_top = 14'd7079;
      4'd5:  inc_top = 14'd7500;
      4'd6:  inc_top = 14'd7946;
      4'd7:  inc_top = 14'd8418;
      4'd8:  inc_top = 14'd8919;
      4'd9:  inc_top = 14'd9449;   // A5, 880 Hz
      4'd10: inc_top = 14'd10011;
      4'd11: inc_top = 14'd10606;
      4'd12: inc_top = 14'd11237;
      4'd13: inc_top = 14'd11905;
      4'd14: inc_top = 14'd12613;
      4'd15: inc_top = 14'd13363;
    endcase
  end
  // Bit of (inc_top >> (3 - octave)) to add at this clock.
  wire [4:0]  inc_index = {cnt[4], k} + {3'b000, ~octave};
  wire [31:0] inc_wide  = {18'b0, inc_top};
  wire        inc_bit   = phase_step && inc_wide[inc_index];

  wire phase_step = (slot == 5'd16) || (slot == 5'd17 && k < 4'd4);
  wire phase_turn = !angle_mode &&
                    (phase_step || (set_angle && shifting) || (set_start && k < 4'd6));
  reg [19:0] phase;
  reg        phase_carry;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      phase       <= 0;
      phase_carry <= 0;
    end else begin
      if (phase_turn) phase <= {phase[0] ^ inc_bit ^ phase_carry, phase[19:1]};
      phase_carry <= phase_step &&
                     ((phase[0] & inc_bit) | (phase_carry & (phase[0] | inc_bit)));
    end
  end

  // -------------------------------------------------------------- envelope
  // Counts up by 1 per sample on attack. On decay the rate halves each time
  // the level halves, which approximates an exponential.
  reg [7:0] env;
  reg [9:0] prescale;
  reg       attack;
  reg       env_tick;
  always @(*) begin
    casez (env[7:5])
      3'b1??:  env_tick = (prescale[3:0] == 0) && (!gate || prescale[6:4] == 0);
      3'b01?:  env_tick = (prescale[4:0] == 0) && (!gate || prescale[7:5] == 0);
      3'b001:  env_tick = (prescale[5:0] == 0) && (!gate || prescale[8:6] == 0);
      default: env_tick = (prescale[6:0] == 0) && (!gate || prescale[9:7] == 0);
    endcase
  end
  wire env_up   = attack && env != 8'd255;
  wire env_down = !attack && env != 0 && env_tick && !(gate && sustain);
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      env      <= 0;
      prescale <= 0;
      attack   <= 0;
    end else begin
      if (capture && !angle_mode) begin
        prescale <= prescale + 1'b1;
        if (env_up || env_down) env <= env + {{7{env_down}}, 1'b1};
        if (!env_up) attack <= 0;
      end
      if (!gate) attack <= 0;
      else if (gate_rise) attack <= 1;
    end
  end

  // ---------------------------------------------------------------- CORDIC
  // z is an angle where 2^14 is one full turn.
  reg [13:0] x, y, z;
  reg carry_x, carry_y, carry_z;
  reg sign_x, sign_y;
  // While iterating: subtract from x and z, add to y. In slots 15 and 31:
  // turn the starting vector by 180 degrees.
  reg dir;

  reg [13:0] atan;
  always @(*) begin
    case (iter)
      4'd0:    atan = 14'd2048;
      4'd1:    atan = 14'd1209;
      4'd2:    atan = 14'd639;
      4'd3:    atan = 14'd324;
      4'd4:    atan = 14'd163;
      4'd5:    atan = 14'd81;
      4'd6:    atan = 14'd41;
      4'd7:    atan = 14'd20;
      4'd8:    atan = 14'd10;
      4'd9:    atan = 14'd5;
      4'd10:   atan = 14'd3;
      default: atan = 14'd1;
    endcase
  end
  wire [15:0] atan_wide = {2'b00, atan};

  // Current bit of x >>> iter and y >>> iter. Once the tap would pass the top
  // of the old value, use its sign bit instead.
  wire        past_top = ({1'b0, k} + {1'b0, iter}) > 5'd13;
  wire [15:0] x_wide   = {2'b00, x};
  wire [15:0] y_wide   = {2'b00, y};
  wire        x_tap    = past_top ? sign_x : x_wide[iter];
  wire        y_tap    = past_top ? sign_y : y_wide[iter];

  // Starting vector, one bit at a time. The envelope sets its length, so volume
  // and FM depth need no multiplier. In angle mode it comes from the pins.
  wire        modulator = second;  // slots 30-31, as opposed to 14-15
  wire [2:0]  start_shift = (modulator && !angle_mode) ? {1'b0, depth} + 3'd1 : 3'd4;
  wire [4:0]  start_index = {1'b0, k} - {2'b00, start_shift};
  wire [7:0]  start_value = angle_mode ? ui_in : env;
  wire        start_mute  = modulator && depth == 0 && !angle_mode;
  wire        start_bit   = (start_index[4:3] == 2'b00) ? start_value[start_index[2:0]] && !start_mute
                                                        : angle_mode && ui_in[7] && k[3];

  // Operands of the z adder. Slots 14 and 30 build the starting angle:
  // carrier = phase + 2 * modulator output, modulator = 1, 2, 3 or 3.5 * phase.
  reg a_z, b_z;
  always @(*) begin
    if (!set_angle) begin
      a_z = z[0];
      b_z = atan_wide[k] ^ dir;
    end else if (!modulator) begin
      a_z = phase[5];
      b_z = y[0] && k != 0;
    end else begin
      a_z = (ratio == 0) ? phase[5] : phase[3];
      case (ratio)
        2'd0: b_z = 1'b1;
        2'd1: b_z = ~phase[4];
        2'd2: b_z = ~phase[5];
        2'd3: b_z = ~phase[6];
      endcase
    end
  end
  wire b_x = y_tap ^ dir;
  wire b_y = x_tap ^ ~dir;

  reg x_in, y_in, z_in;
  always @(*) begin
    // x
    if (finish) x_in = start_bit;
    else if (set_start) x_in = (angle_mode ? x[0] : start_bit) ^ dir;
    else x_in = x[0] ^ b_x ^ carry_x;
    // y
    if (finish) y_in = z[0];
    else if (set_start) y_in = angle_mode && (start_bit ^ dir);
    else y_in = y[0] ^ b_y ^ carry_y;
    // z: 32 is half an output step, so the 8-bit angle is rounded
    if (finish) z_in = z[0];
    else if (set_start) z_in = (k == 4'd5) || (k == 4'd13 && dir);
    else z_in = a_z ^ b_z ^ carry_z;
  end

  wire finish_angle = finish && angle_mode;
  wire x_shift = shifting && (iterating || set_start || finish_angle);
  wire y_shift = shifting && (iterating || set_start || finish_angle || (set_angle && k != 0));
  wire z_shift = shifting && (iterating || set_angle || finish_angle || (set_start && angle_mode));

  always @(posedge clk) begin
    if (x_shift) x <= {x_in, x[13:1]};
    if (y_shift) y <= {y_in, y[13:1]};
    if (z_shift) z <= {z_in, z[13:1]};
    // CORDIC only converges within +-99 degrees, so starting angles beyond
    // +-90 are turned by 180, which makes the top two bits equal.
    else if (set_start && !angle_mode) z[13] <= z[12];

    if (load_y) begin
      dir <= x[13];
    end else if (k == 4'd14) begin
      sign_x <= x[13];
      sign_y <= y[13];
      if (set_angle) dir <= (z[13] ^ z[12]) && env != 0 && !start_mute;
      else dir <= angle_mode ? y[13] : ~z[13];
    end

    if (k == 4'd15) begin
      carry_x <= dir;
      carry_y <= ~dir;
      // The next slot is 14 or 30: add for the carrier, subtract for the modulator.
      carry_z <= (iter == 4'd13) ? second : dir;
    end else if (shifting) begin
      carry_x <= (x[0] & b_x) | (carry_x & (x[0] | b_x));
      carry_y <= (y[0] & b_y) | (carry_y & (y[0] | b_y));
      carry_z <= (a_z & b_z) | (carry_z & (a_z | b_z));
    end
  end

  // --------------------------------------------------- output and 1-bit DAC
  // First-order sigma-delta: the carry of a running sum, so the density of 1s
  // is proportional to the sample value.
  reg [11:0] sample;  // offset binary in synth mode, angle in angle mode
  reg [11:0] dac_sum;
  reg        dac_out;
  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      sample  <= 12'h800;
      dac_sum <= 0;
      dac_out <= 0;
    end else begin
      if (capture) sample <= {y[13] ^ ~angle_mode, y[12:2]};
      {dac_out, dac_sum} <= {1'b0, dac_sum} + {1'b0, sample};
    end
  end

  assign uo_out  = sample[11:4];
  assign uio_out = {dac_out, 7'b0};
  assign uio_oe  = 8'b1000_0000;

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, uio_in[7], 1'b0};

endmodule
