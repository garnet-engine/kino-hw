require "spec"
require "../src/kino-hw"

private def make_gradient_rgba(width : Int32, height : Int32, shift : Int32) : Bytes
  rgba = Bytes.new(width * height * 4)
  height.times do |row|
    width.times do |col|
      off = (row * width + col) * 4
      rgba[off] = ((col * 255 // Math.max(1, width - 1) + shift) & 0xFF).to_u8
      rgba[off + 1] = ((row * 255 // Math.max(1, height - 1)) & 0xFF).to_u8
      rgba[off + 2] = (((col + row) * 128 // Math.max(1, width + height) + shift) & 0xFF).to_u8
      rgba[off + 3] = 255_u8
    end
  end
  rgba
end

private def rgb_psnr(a : Bytes, b : Bytes, width : Int32, height : Int32) : Float64
  mse = 0.0
  pixels = width * height
  pixels.times do |idx|
    base = idx * 4
    3.times do |channel|
      diff = a[base + channel].to_f64 - b[base + channel].to_f64
      mse += diff * diff
    end
  end
  mse /= (pixels * 3).to_f64
  return 99.0 if mse < 1e-6
  10.0 * Math.log10((255.0 * 255.0) / mse)
end

describe Kino::HW do
  it "converts Frame cleanly between RGBA8, NV12, and I420" do
    width = 32
    height = 24
    rgba = make_gradient_rgba(width, height, 0)
    frame = Kino::Video::Frame.from_rgba(rgba, width, height)

    y_nv12 = Bytes.new(width * height)
    uv_nv12 = Bytes.new(width * (height // 2))
    frame.to_nv12(y_nv12, uv_nv12)

    nv12_frame = Kino::Video::Frame.new(
      width, height, Kino::Video::PixelFormat::NV12,
      [y_nv12, uv_nv12], [width, width],
      color_space: Kino::Video::ColorSpace::BT601,
      color_range: Kino::Video::ColorRange::Limited,
    )

    y_i420 = Bytes.new(width * height)
    u_i420 = Bytes.new((width // 2) * (height // 2))
    v_i420 = Bytes.new((width // 2) * (height // 2))
    nv12_frame.to_i420(y_i420, u_i420, v_i420)

    i420_frame = Kino::Video::Frame.new(
      width, height, Kino::Video::PixelFormat::I420,
      [y_i420, u_i420, v_i420], [width, width // 2, width // 2],
      color_space: Kino::Video::ColorSpace::BT601,
      color_range: Kino::Video::ColorRange::Limited,
    )

    nv12_rgba = nv12_frame.to_rgba
    i420_rgba = i420_frame.to_rgba
    nv12_rgba.should eq(i420_rgba)
    rgb_psnr(rgba, nv12_rgba, width, height).should be > 35.0
  end

  it "round-trips hardware H.264 encode and decode over IO streams when hardware acceleration is available" do
    next unless Kino::HW.available?

    width = 128
    height = 96
    src_frames = Array(Bytes).new(6) { |idx| make_gradient_rgba(width, height, idx * 12) }

    annex_b_io = IO::Memory.new
    enc = Kino::HW::AnnexBStreamEncoder.new(annex_b_io, width, height, fps: 30, bitrate: 1_500_000)
    begin
      src_frames.each_with_index do |rgba, idx|
        enc.write_frame(Kino::Video::Frame.from_rgba(rgba, width, height, index: idx))
      end
    ensure
      enc.close
    end

    annex_b_io.size.should be > 64
    annex_b_io.rewind

    decoded = [] of Kino::Video::Frame
    dec = Kino::HW::AnnexBStreamDecoder.new(annex_b_io, fps: 30.0)
    begin
      while frame = dec.read_frame
        decoded << frame
      end
    ensure
      dec.close
    end

    decoded.size.should eq(src_frames.size)
    decoded.each_with_index do |dec_frame, idx|
      dec_frame.width.should eq(width)
      dec_frame.height.should eq(height)
      dec_frame.pixel_format.should eq(Kino::Video::PixelFormat::NV12)
      psnr = rgb_psnr(src_frames[idx], dec_frame.to_rgba, width, height)
      psnr.should be > 28.0
    end
  end

  it "hardware-decodes real ffmpeg H.264 Annex-B streams when hardware acceleration is available" do
    next unless Kino::HW.available?
    ffmpeg = Process.find_executable("ffmpeg")
    next unless ffmpeg

    h264_tmp = File.tempfile("kino-hw-src", ".h264")
    begin
      status = Process.run(
        ffmpeg,
        [
          "-y", "-v", "error",
          "-f", "lavfi", "-i", "testsrc2=size=160x120:rate=30:duration=0.3",
          "-c:v", "libx264", "-profile:v", "baseline", "-pix_fmt", "yuv420p",
          "-f", "h264", h264_tmp.path,
        ],
        output: Process::Redirect::Close,
        error: Process::Redirect::Close,
      )
      next unless status.success?

      frames = [] of Kino::Video::Frame
      File.open(h264_tmp.path, "rb") do |io|
        dec = Kino::HW::AnnexBStreamDecoder.new(io, fps: 30.0)
        begin
          while frame = dec.read_frame
            frames << frame
          end
        ensure
          dec.close
        end
      end

      frames.size.should be >= 8
      frames.first.width.should eq(160)
      frames.first.height.should eq(120)
      frames.first.pixel_format.should eq(Kino::Video::PixelFormat::NV12)
      rgba = frames.first.to_rgba
      rgba.size.should eq(160 * 120 * 4)
      rgba.any? { |byte| byte != 0_u8 && byte != 255_u8 }.should be_true
    ensure
      h264_tmp.delete
    end
  end
end
