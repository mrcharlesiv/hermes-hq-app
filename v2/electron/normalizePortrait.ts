import { nativeImage } from 'electron'
import { portraitLimits } from './gatewayPortraits'

export function normalizePortrait(bytes: Buffer): Uint8Array {
  // Re-encode pixels, discarding metadata and any trailing/polyglot payload.
  const image = nativeImage.createFromBuffer(bytes)
  const {width, height} = image.getSize()
  if (image.isEmpty() || width < 1 || height < 1 || width > portraitLimits.side || height > portraitLimits.side || width * height > portraitLimits.pixels)
    throw Error('Invalid gateway picture.')
  const small = Math.max(width, height) > 96 ? image.resize(width >= height ? {width:96} : {height:96}) : image
  return new Uint8Array(small.toPNG())
}
