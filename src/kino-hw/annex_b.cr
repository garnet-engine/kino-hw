module Kino::HW
  # Annex-B (`00 00 00 01`) <-> AVCC/HVCC length-prefixed NAL helpers and direct
  # `IO` streaming adapters for hardware-accelerated elementary video streams.
  module AnnexB
    # Splits an Annex-B byte buffer into raw NAL unit slices (without start codes).
    def self.split_nals(data : Bytes) : Array(Bytes)
      nals = [] of Bytes
      offsets = find_start_codes(data)
      offsets.each_with_index do |(start_off, sc_len), idx|
        nal_start = start_off + sc_len
        nal_end = idx + 1 < offsets.size ? offsets[idx + 1][0] : data.size
        while nal_end > nal_start && data[nal_end - 1] == 0_u8
          nal_end -= 1
        end
        nals << data[nal_start, nal_end - nal_start] if nal_end > nal_start
      end
      nals
    end

    # Builds an ISO/IEC 14496-15 `avcC` decoder configuration record from SPS & PPS NALs.
    def self.build_avcc(sps : Bytes, pps : Bytes, nal_length_size : Int32 = 4) : Bytes
      raise Error.new("Invalid SPS NAL unit") if sps.size < 4
      io = IO::Memory.new
      be = IO::ByteFormat::BigEndian
      io.write_byte(1_u8)
      io.write_byte(sps[1])
      io.write_byte(sps[2])
      io.write_byte(sps[3])
      io.write_byte((0xFC_u8 | ((nal_length_size - 1) & 0x03)).to_u8)
      io.write_byte(0xE1_u8) # 1 SPS
      io.write_bytes(sps.size.to_u16, be)
      io.write(sps)
      io.write_byte(1_u8) # 1 PPS
      io.write_bytes(pps.size.to_u16, be)
      io.write(pps)
      io.to_slice
    end

    # Packs one or more raw NAL units into a 4-byte length-prefixed AVCC access unit.
    def self.pack_avcc(nals : Array(Bytes)) : Bytes
      io = IO::Memory.new
      be = IO::ByteFormat::BigEndian
      nals.each do |nal|
        io.write_bytes(nal.size.to_u32, be)
        io.write(nal)
      end
      io.to_slice
    end

    # Converts a 4-byte length-prefixed AVCC access unit to Annex-B start-code framing.
    def self.avcc_to_annex_b(avcc_payload : Bytes, io : IO) : Nil
      pos = 0
      while pos + 4 <= avcc_payload.size
        nal_len = IO::ByteFormat::BigEndian.decode(UInt32, avcc_payload[pos, 4]).to_i32
        pos += 4
        break if nal_len <= 0 || pos + nal_len > avcc_payload.size
        io.write(Bytes[0_u8, 0_u8, 0_u8, 1_u8])
        io.write(avcc_payload[pos, nal_len])
        pos += nal_len
      end
    end

    private def self.find_start_codes(data : Bytes) : Array({Int32, Int32})
      offsets = [] of {Int32, Int32}
      pos = 0
      while pos + 3 <= data.size
        if data[pos] == 0_u8 && data[pos + 1] == 0_u8
          if data[pos + 2] == 1_u8
            offsets << {pos, 3}
            pos += 3
            next
          elsif pos + 4 <= data.size && data[pos + 2] == 0_u8 && data[pos + 3] == 1_u8
            offsets << {pos, 4}
            pos += 4
            next
          end
        end
        pos += 1
      end
      offsets
    end
  end

  # Streaming hardware H.264 Annex-B encoder writing directly to any Crystal `IO`.
  class AnnexBStreamEncoder
    getter width : Int32
    getter height : Int32
    getter fps : Int32

    @io : IO
    @encoder : VideoEncoder
    @wrote_headers : Bool = false

    def initialize(@io : IO, @width : Int32, @height : Int32, *, @fps : Int32 = 30, bitrate : Int32 = 2_000_000)
      @encoder = VideoEncoder.new(@width, @height, fps: @fps, bitrate: bitrate, codec: "avc1")
    end

    def write_frame(frame : Kino::Video::Frame) : Nil
      samples = @encoder.encode_frame(frame)
      samples.each do |sample|
        if !@wrote_headers && !@encoder.avcc_config.empty?
          write_sps_pps_from_avcc(@encoder.avcc_config)
          @wrote_headers = true
        end
        AnnexB.avcc_to_annex_b(sample.data, @io)
      end
    end

    def close : Nil
      @encoder.close
    end

    private def write_sps_pps_from_avcc(avcc : Bytes) : Nil
      return if avcc.size < 7
      be = IO::ByteFormat::BigEndian
      pos = 5
      num_sps = (avcc[pos] & 0x1F_u8).to_i32
      pos += 1
      num_sps.times do
        break if pos + 2 > avcc.size
        len = be.decode(UInt16, avcc[pos, 2]).to_i32
        pos += 2
        break if pos + len > avcc.size
        @io.write(Bytes[0_u8, 0_u8, 0_u8, 1_u8])
        @io.write(avcc[pos, len])
        pos += len
      end
      return if pos >= avcc.size
      num_pps = avcc[pos].to_i32
      pos += 1
      num_pps.times do
        break if pos + 2 > avcc.size
        len = be.decode(UInt16, avcc[pos, 2]).to_i32
        pos += 2
        break if pos + len > avcc.size
        @io.write(Bytes[0_u8, 0_u8, 0_u8, 1_u8])
        @io.write(avcc[pos, len])
        pos += len
      end
    end
  end

  # Streaming hardware H.264 Annex-B decoder reading directly from any Crystal `IO`.
  class AnnexBStreamDecoder
    @nals : Array(Bytes)
    @nal_pos : Int32 = 0
    @sps : Bytes? = nil
    @pps : Bytes? = nil
    @decoder : VideoDecoder? = nil
    @fps : Float64
    @frame_index : Int32 = 0

    def initialize(io : IO, *, @fps : Float64 = 30.0)
      raw = io.getb_to_end
      @nals = AnnexB.split_nals(raw)
    end

    def read_frame : Kino::Video::Frame?
      while @nal_pos < @nals.size
        nal = @nals[@nal_pos]
        @nal_pos += 1
        next if nal.empty?
        nal_type = nal[0] & 0x1F_u8
        case nal_type
        when 7_u8
          @sps = nal
          init_decoder_if_ready
        when 8_u8
          @pps = nal
          init_decoder_if_ready
        when 1_u8, 5_u8
          dec = @decoder
          next unless dec
          au = AnnexB.pack_avcc([nal])
          pts = @frame_index.to_f64 / @fps
          dur = 1.0 / @fps
          frame = dec.decode_sample(au, pts: pts, duration: dur, index: @frame_index, keyframe: nal_type == 5_u8)
          if frame
            @frame_index += 1
            return frame
          end
        end
      end
    end

    def close : Nil
      @decoder.try(&.close)
    end

    private def init_decoder_if_ready : Nil
      return if @decoder
      sps = @sps
      pps = @pps
      return unless sps && pps
      avcc = AnnexB.build_avcc(sps, pps)
      @decoder = VideoDecoder.new("avc1", avcc)
    end
  end
end
