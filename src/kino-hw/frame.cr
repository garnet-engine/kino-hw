module Kino::Video
  class Error < Exception
  end

  # Universal raw video pixel layouts ("PCM equivalent" for decoded video frames).
  # - `NV12`: 2-plane 4:2:0 YUV (`Y` full-res `R8`, interleaved `UV` half-res `RG8`, 1.5 bytes/px) — native output of VideoToolbox, D3D11VA, VA-API, Vulkan Video.
  # - `I420`: 3-plane 4:2:0 YUV (`Y`, `U`, `V` planar `R8`, 1.5 bytes/px) — native output of pure-Crystal software decoders (`Kino::H264`).
  # - `RGBA8`: 1-plane 32-bit packed RGBA (`4` bytes/px) — uncompressed / alpha video.
  enum PixelFormat
    NV12
    I420
    RGBA8
  end

  enum ColorSpace
    BT709
    BT601
    BT2020
  end

  enum ColorRange
    Limited
    Full
  end

  # One decoded raw video frame carrying planar YUV (`NV12` / `I420`) or `RGBA8`
  # pixel planes, per-plane row strides, color metadata, and presentation timing.
  struct Frame
    getter width : Int32
    getter height : Int32
    getter pts : Float64
    getter duration : Float64
    getter index : Int32
    getter? keyframe : Bool
    getter pixel_format : PixelFormat
    getter color_space : ColorSpace
    getter color_range : ColorRange
    getter planes : Array(Bytes)
    getter strides : Array(Int32)

    def initialize(
      @width : Int32,
      @height : Int32,
      @pixel_format : PixelFormat,
      @planes : Array(Bytes),
      @strides : Array(Int32),
      *,
      @pts : Float64 = 0.0,
      @duration : Float64 = 0.0,
      @index : Int32 = 0,
      @keyframe : Bool = false,
      @color_space : ColorSpace = ColorSpace::BT709,
      @color_range : ColorRange = ColorRange::Limited,
    )
    end

    def self.from_rgba(
      rgba : Bytes,
      width : Int32,
      height : Int32,
      *,
      stride : Int32? = nil,
      pts : Float64 = 0.0,
      duration : Float64 = 0.0,
      index : Int32 = 0,
      keyframe : Bool = true,
    ) : Frame
      row_stride = stride || (width * 4)
      new(width, height, PixelFormat::RGBA8, [rgba], [row_stride],
        pts: pts, duration: duration, index: index, keyframe: keyframe)
    end

    # Converts this frame to tightly packed top-down `RGBA8` bytes inside *dest*
    # (`dest.size >= width * height * 4`).
    def to_rgba(dest : Bytes) : Nil
      expected = @width * @height * 4
      raise ArgumentError.new("RGBA destination buffer too small (#{dest.size} < #{expected})") if dest.size < expected

      case @pixel_format
      in .rgba8? then copy_rgba(dest)
      in .nv12?  then convert_nv12_to_rgba(dest)
      in .i420?  then convert_i420_to_rgba(dest)
      end
    end

    def to_rgba : Bytes
      dest = Bytes.new(@width * @height * 4)
      to_rgba(dest)
      dest
    end

    # Converts this frame into tightly packed `NV12` planes (`y_dest`: `w*h`, `uv_dest`: `w*(h/2)`).
    def to_nv12(y_dest : Bytes, uv_dest : Bytes) : Nil
      uv_h = (@height + 1) // 2
      uv_w = (@width + 1) // 2
      case @pixel_format
      in .nv12?
        copy_plane(@planes[0], @strides[0], y_dest, @width, @width, @height)
        copy_plane(@planes[1], @strides[1], uv_dest, uv_w * 2, uv_w * 2, uv_h)
      in .i420?
        copy_plane(@planes[0], @strides[0], y_dest, @width, @width, @height)
        interleave_uv(@planes[1], @strides[1], @planes[2], @strides[2], uv_dest, uv_w, uv_h)
      in .rgba8?
        rgba_to_nv12(y_dest, uv_dest)
      end
    end

    # Converts this frame into tightly packed `I420` (`YUV420P`) planes.
    def to_i420(y_dest : Bytes, u_dest : Bytes, v_dest : Bytes) : Nil
      uv_h = (@height + 1) // 2
      uv_w = (@width + 1) // 2
      case @pixel_format
      in .i420?
        copy_plane(@planes[0], @strides[0], y_dest, @width, @width, @height)
        copy_plane(@planes[1], @strides[1], u_dest, uv_w, uv_w, uv_h)
        copy_plane(@planes[2], @strides[2], v_dest, uv_w, uv_w, uv_h)
      in .nv12?
        copy_plane(@planes[0], @strides[0], y_dest, @width, @width, @height)
        deinterleave_uv(@planes[1], @strides[1], u_dest, v_dest, uv_w, uv_h)
      in .rgba8?
        uv_tmp = Bytes.new(uv_w * 2 * uv_h)
        rgba_to_nv12(y_dest, uv_tmp)
        deinterleave_uv(uv_tmp, uv_w * 2, u_dest, v_dest, uv_w, uv_h)
      end
    end

    private def copy_rgba(dest : Bytes) : Nil
      src = @planes[0]
      stride = @strides[0]
      row_bytes = @width * 4
      if stride == row_bytes
        dest[0, row_bytes * @height].copy_from(src[0, row_bytes * @height])
      else
        @height.times do |row|
          dest[row * row_bytes, row_bytes].copy_from(src[row * stride, row_bytes])
        end
      end
    end

    private def copy_plane(src : Bytes, src_stride : Int32, dst : Bytes, dst_stride : Int32, row_bytes : Int32, rows : Int32) : Nil
      if src_stride == row_bytes && dst_stride == row_bytes
        dst[0, row_bytes * rows].copy_from(src[0, row_bytes * rows])
      else
        rows.times do |row|
          dst[row * dst_stride, row_bytes].copy_from(src[row * src_stride, row_bytes])
        end
      end
    end

    private def interleave_uv(
      u_src : Bytes,
      u_stride : Int32,
      v_src : Bytes,
      v_stride : Int32,
      uv_dest : Bytes,
      uv_w : Int32,
      uv_h : Int32,
    ) : Nil
      uv_h.times do |row|
        u_off = row * u_stride
        v_off = row * v_stride
        dst_off = row * uv_w * 2
        uv_w.times do |col|
          uv_dest[dst_off + col * 2] = u_src[u_off + col]
          uv_dest[dst_off + col * 2 + 1] = v_src[v_off + col]
        end
      end
    end

    private def deinterleave_uv(
      uv_src : Bytes,
      uv_stride : Int32,
      u_dest : Bytes,
      v_dest : Bytes,
      uv_w : Int32,
      uv_h : Int32,
    ) : Nil
      uv_h.times do |row|
        src_off = row * uv_stride
        dst_off = row * uv_w
        uv_w.times do |col|
          u_dest[dst_off + col] = uv_src[src_off + col * 2]
          v_dest[dst_off + col] = uv_src[src_off + col * 2 + 1]
        end
      end
    end

    private def yuv_matrix : {Int32, Int32, Int32, Int32, Int32, Int32}
      limited = @color_range.limited?
      y_off = limited ? 16 : 0
      y_scale = limited ? 298 : 256
      case @color_space
      in .bt709?
        limited ? {y_off, y_scale, 459, 55, 136, 541} : {y_off, y_scale, 403, 48, 120, 475}
      in .bt2020?
        limited ? {y_off, y_scale, 430, 48, 166, 548} : {y_off, y_scale, 378, 42, 146, 482}
      in .bt601?
        limited ? {y_off, y_scale, 409, 100, 208, 516} : {y_off, y_scale, 359, 88, 183, 454}
      end
    end

    private def convert_nv12_to_rgba(dest : Bytes) : Nil
      y_plane = @planes[0]
      uv_plane = @planes[1]
      y_stride = @strides[0]
      uv_stride = @strides[1]
      y_off, y_scale, cr_r, cb_g, cr_g, cb_b = yuv_matrix

      @height.times do |row|
        y_row = row * y_stride
        uv_row = (row >> 1) * uv_stride
        dst_row = row * @width * 4
        @width.times do |col|
          yv = (y_plane[y_row + col].to_i32 - y_off) * y_scale
          uv_idx = uv_row + (col & ~1)
          cb = uv_plane[uv_idx].to_i32 - 128
          cr = uv_plane[uv_idx + 1].to_i32 - 128
          dst = dst_row + col * 4
          dest[dst] = clamp_u8((yv + cr_r * cr + 128) >> 8)
          dest[dst + 1] = clamp_u8((yv - cb_g * cb - cr_g * cr + 128) >> 8)
          dest[dst + 2] = clamp_u8((yv + cb_b * cb + 128) >> 8)
          dest[dst + 3] = 255_u8
        end
      end
    end

    private def convert_i420_to_rgba(dest : Bytes) : Nil
      y_plane = @planes[0]
      u_plane = @planes[1]
      v_plane = @planes[2]
      y_stride = @strides[0]
      u_stride = @strides[1]
      v_stride = @strides[2]
      y_off, y_scale, cr_r, cb_g, cr_g, cb_b = yuv_matrix

      @height.times do |row|
        y_row = row * y_stride
        u_row = (row >> 1) * u_stride
        v_row = (row >> 1) * v_stride
        dst_row = row * @width * 4
        @width.times do |col|
          yv = (y_plane[y_row + col].to_i32 - y_off) * y_scale
          cb = u_plane[u_row + (col >> 1)].to_i32 - 128
          cr = v_plane[v_row + (col >> 1)].to_i32 - 128
          dst = dst_row + col * 4
          dest[dst] = clamp_u8((yv + cr_r * cr + 128) >> 8)
          dest[dst + 1] = clamp_u8((yv - cb_g * cb - cr_g * cr + 128) >> 8)
          dest[dst + 2] = clamp_u8((yv + cb_b * cb + 128) >> 8)
          dest[dst + 3] = 255_u8
        end
      end
    end

    private def rgba_to_nv12(y_dest : Bytes, uv_dest : Bytes) : Nil
      src = @planes[0]
      stride = @strides[0]
      uv_w = (@width + 1) // 2
      @height.times do |row|
        src_row = row * stride
        y_row = row * @width
        @width.times do |col|
          off = src_row + col * 4
          red = src[off].to_i32
          green = src[off + 1].to_i32
          blue = src[off + 2].to_i32
          y_val = ((66 * red + 129 * green + 25 * blue + 128) >> 8) + 16
          y_dest[y_row + col] = clamp_u8(y_val)
          if row.even? && col.even?
            u_val = ((-38 * red - 74 * green + 112 * blue + 128) >> 8) + 128
            v_val = ((112 * red - 94 * green - 18 * blue + 128) >> 8) + 128
            uv_idx = (row >> 1) * uv_w * 2 + col
            uv_dest[uv_idx] = clamp_u8(u_val)
            uv_dest[uv_idx + 1] = clamp_u8(v_val)
          end
        end
      end
    end

    private def clamp_u8(value : Int32) : UInt8
      value < 0 ? 0_u8 : (value > 255 ? 255_u8 : value.to_u8)
    end
  end
end
