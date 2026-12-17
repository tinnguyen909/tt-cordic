/*
 * Copyright (c) 2026 Tin Nguyen
 * SPDX-License-Identifier: Apache-2.0
 *
 * CORDIC FM synthesizer and angle sensor for Tiny Tapeout.
 *
 * One CORDIC unit is shared. In synth mode it runs twice per audio sample:
 * first for the FM modulator, then for the carrier whose phase it shifts.
 * In angle mode it runs in reverse to find the angle of an (X, Y) vector.
 * A bit-exact Python model lives in model/cordic_synth.py.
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
  always @(posedge clk) begin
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
  wire gate       = gate_s[1];
  wire gate_rise  = gate_s[1] & ~gate_s[2];
  wire angle_mode = angle_s[1];
  wire load_x     = angle_mode & load_x_s[1] & ~load_x_s[2];
  wire load_y     = angle_mode & load_y_s[1] & ~load_y_s[2];

  // ------------------------------------------------------------- sequencer
  // Synth mode: 512 clocks per sample (48.8 kHz at 25 MHz).
  //   511: load modulator, 0-11: iterate, 15: load carrier,
  //   16-27: iterate, 31: capture sample
  // Angle mode: load_y restarts the count at 0, 0-11: iterate, 15: capture angle,
  //   then the count stops at 511.
  reg [8:0] cnt;
  always @(posedge clk) begin
    if (!rst_n) cnt <= 9'd511;
    else if (load_y) cnt <= 0;
    else if (!(angle_mode && cnt == 9'd511)) cnt <= cnt + 1'b1;
  end
  wire [3:0] iter = cnt[3:0];
  wire iterate      = (iter < 4'd12) && (cnt[8:5] == 0) && !(angle_mode && cnt[4]);
  wire load_mod     = !angle_mode && cnt == 9'd511;
  wire load_carrier = !angle_mode && cnt == 9'd15;
  wire end_sample   = !angle_mode && cnt == 9'd31;
  wire end_angle    = angle_mode && cnt == 9'd15;

  // ----------------------------------------------------- phase accumulator
  // Runs at half the note frequency so that a 3.5x modulator stays continuous.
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
  wire [13:0] inc = inc_top >> ~octave;  // ~octave == 3 - octave

  reg [19:0] phase;
  always @(posedge clk) begin
    if (!rst_n) phase <= 0;
    else if (end_sample) phase <= phase + {6'b0, inc};
  end

  // Modulator angle: 1, 2, 3 or 3.5 times the note frequency.
  wire [13:0] p1 = phase[19:6], p2 = phase[18:5], p4 = phase[17:4], p8 = phase[16:3];
  reg  [13:0] mod_angle;
  always @(*) begin
    case (ratio)
      2'd0: mod_angle = p2;
      2'd1: mod_angle = p8 - p4;
      2'd2: mod_angle = p8 - p2;
      2'd3: mod_angle = p8 - p1;
    endcase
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
  always @(posedge clk) begin
    if (!rst_n) begin
      env      <= 0;
      prescale <= 0;
      attack   <= 0;
    end else begin
      if (end_sample) begin
        prescale <= prescale + 1'b1;
        if (attack) begin
          if (env == 8'd255) attack <= 0;
          else env <= env + 1'b1;
        end else if (env != 0 && env_tick && !(gate && sustain)) begin
          env <= env - 1'b1;
        end
      end
      if (!gate) attack <= 0;
      else if (gate_rise) attack <= 1;
    end
  end

  // ---------------------------------------------------------------- CORDIC
  // z is an angle where 2^14 is one full turn.
  reg signed [13:0] x, y, z;

  reg [11:0] atan;
  always @(*) begin
    case (iter)
      4'd0:    atan = 12'd2048;
      4'd1:    atan = 12'd1209;
      4'd2:    atan = 12'd639;
      4'd3:    atan = 12'd324;
      4'd4:    atan = 12'd163;
      4'd5:    atan = 12'd81;
      4'd6:    atan = 12'd41;
      4'd7:    atan = 12'd20;
      4'd8:    atan = 12'd10;
      4'd9:    atan = 12'd5;
      4'd10:   atan = 12'd3;
      default: atan = 12'd1;
    endcase
  end

  // Rotation drives z to 0 (gives sine); vectoring drives y to 0 (gives angle).
  wire rotate_pos = angle_mode ? y[13] : ~z[13];
  wire signed [13:0] x_shift = x >>> iter;
  wire signed [13:0] y_shift = y >>> iter;
  wire signed [13:0] atan_s  = {2'b00, atan};

  // Subtract by inverting and adding 1, so each axis needs only one adder.
  wire [13:0] x_next = x + (y_shift ^ {14{rotate_pos}}) + {13'b0, rotate_pos};
  wire [13:0] y_next = y + (x_shift ^ {14{~rotate_pos}}) + {13'b0, ~rotate_pos};
  wire [13:0] z_next = z + (atan_s ^ {14{rotate_pos}}) + {13'b0, rotate_pos};

  // Starting point for a rotation. The envelope sets the starting length, so
  // volume and FM depth need no multiplier.
  reg [13:0] start_x;
  always @(*) begin
    if (load_carrier) start_x = {2'b00, env, 4'b0000};
    else
      case (depth)
        2'd0: start_x = 14'd0;
        2'd1: start_x = {4'b0000, env, 2'b00};
        2'd2: start_x = {3'b000, env, 3'b000};
        2'd3: start_x = {2'b00, env, 4'b0000};
      endcase
  end
  wire [13:0] start_z = load_carrier ? p2 + {y[12:0], 1'b0} : mod_angle;
  // CORDIC only converges within +-99 degrees, so turn by 180 first if needed.
  wire flip = start_z[13] ^ start_z[12];

  always @(posedge clk) begin
    if (load_x) begin
      x <= {{2{ui_in[7]}}, ui_in, 4'b0000};
    end else if (load_y) begin
      // 32 is half an output step, so the 8-bit result is rounded.
      x <= x[13] ? ~x : x;
      y <= {{2{ui_in[7]}}, ui_in, 4'b0000} ^ {14{x[13]}};
      z <= {x[13], 13'd32};
    end else if (load_mod || load_carrier) begin
      x <= (flip && start_x != 0) ? ~start_x : start_x;
      y <= 0;
      z <= {start_z[13] ^ flip, start_z[12:0]};
    end else if (iterate) begin
      x <= x_next;
      y <= y_next;
      z <= z_next;
    end
  end

  // --------------------------------------------------- output and 1-bit DAC
  // First-order sigma-delta: the carry of a running sum, so the density of 1s
  // is proportional to the sample value.
  reg [11:0] sample;  // offset binary in synth mode, angle in angle mode
  reg [11:0] dac_sum;
  reg        dac_out;
  always @(posedge clk) begin
    if (!rst_n) begin
      sample  <= 12'h800;
      dac_sum <= 0;
      dac_out <= 0;
    end else begin
      if (end_sample) sample <= {~y[13], y[12:2]};
      else if (end_angle) sample <= z[13:2];
      {dac_out, dac_sum} <= {1'b0, dac_sum} + {1'b0, sample};
    end
  end

  assign uo_out  = sample[11:4];
  assign uio_out = {dac_out, 7'b0};
  assign uio_oe  = 8'b1000_0000;

  // List all unused inputs to prevent warnings
  wire _unused = &{ena, uio_in[7], 1'b0};

endmodule
