{% unless flag?(:darwin) %}
  module Kino::HW
    def self.available? : Bool
      false
    end

    def self.backend_name : String
      {% if flag?(:linux) %}
        "Software (VA-API unavailable)"
      {% elsif flag?(:win32) %}
        "Software (MediaFoundation unavailable)"
      {% else %}
        "Software"
      {% end %}
    end

    def self.decode_supported?(codec : String) : Bool
      false
    end

    def self.encode_supported?(codec : String) : Bool
      false
    end

    class VideoDecoder
      getter codec : String
      getter nal_length_size : Int32 = 4
      getter? closed : Bool = false

      def initialize(@codec : String, codec_config : Bytes)
        raise Error.new("Hardware video decoding is not available on this platform (#{Kino::HW.backend_name})")
      end

      def decode_sample(sample : Bytes, *, pts : Float64 = 0.0, duration : Float64 = 0.0,
                        index : Int32 = 0, keyframe : Bool = false) : Kino::Video::Frame?
        nil
      end

      def close : Nil
        @closed = true
      end
    end

    class VideoEncoder
      record EncodedSample, data : Bytes, keyframe : Bool

      getter width : Int32
      getter height : Int32
      getter fps : Int32
      getter bitrate : Int32
      getter codec : String
      getter avcc_config : Bytes = Bytes.empty
      getter? closed : Bool = false

      def initialize(@width : Int32, @height : Int32, *, @fps : Int32 = 30, @bitrate : Int32 = 2_000_000, @codec : String = "avc1")
        raise Error.new("Hardware video encoding is not available on this platform (#{Kino::HW.backend_name})")
      end

      def encode_frame(frame : Kino::Video::Frame) : Array(EncodedSample)
        [] of EncodedSample
      end

      def close : Nil
        @closed = true
      end
    end
  end
{% end %}
