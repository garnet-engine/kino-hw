require "./kino-hw/frame"
require "./kino-hw/videotoolbox"
require "./kino-hw/fallback"
require "./kino-hw/annex_b"

module Kino
  module HW
    VERSION = "0.1.0"

    alias Error = Kino::Video::Error
    alias Frame = Kino::Video::Frame
    alias PixelFormat = Kino::Video::PixelFormat
    alias ColorSpace = Kino::Video::ColorSpace
    alias ColorRange = Kino::Video::ColorRange
  end
end
