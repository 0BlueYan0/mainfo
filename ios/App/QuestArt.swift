import Foundation

/// Pictures of things in quests, 12 by 12 and drawn for the app. They are the pictures of the demo
/// and of the board that says there is nothing to do. Nothing of the game is in here.
enum QuestArt: String, CaseIterable, Sendable {
    case gearGrey = "a00"
    case gearCopper = "a01"
    case gearGold = "a02"
    case gearGreen = "a03"
    case bookBlue = "a04"
    case bookGreen = "a05"
    case bookPurple = "a06"
    case pickGrey = "a07"
    case pickBlue = "a08"
    case ingotGrey = "a09"
    case ingotCopper = "a0a"
    case ingotGold = "a0b"
    case crystalBlue = "a0c"
    case dustGrey = "a0d"
    case dustRed = "a0e"
    case leverGrey = "a0f"
    case bucketBlue = "a10"
    case saplingGreen = "a11"
    case blockGrey = "a12"
    case blockCopper = "a13"
    case blockGold = "a14"
    case blockBlue = "a15"
    case blockPurple = "a16"

    /// The name to ask `quests/icons` for.
    var name: String { rawValue }

    var png: Data { Data(base64Encoded: base64)! }

    private var base64: String {
        switch self {
        case .gearGrey:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAtklEQVR42o1SIQ7DMAy8VHlJYUBJX7IXDOwJhgNTHlA6NlBYFF6pUkmkkUlTQOG+koLJkZ0OzMzxnX1nx6AK1/ZZ5tvnZWTeMEgC57jgNgyqCdcbCeLH+HwrsCQbWZjjosAcnqhIs1IKg1PaAABd5w7eTN05pQ1hfAAATueLInmir4dfMurgqUZKYnO1JE9UiJbNSKKUwWR1D9f2eQpr5n1PYVX51d/LHWy9Oi6oziPy4Q7/fo0dnFJxjkZBOPgAAAAASUVORK5CYII="
        case .gearCopper:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAvElEQVR42mNkQANaSsb/kfnX7p1lROYzwRQhKzwzPZJhfYI4iiEweSZkRTDBxyf3oShG1syILHFmeiSKYhgIXPAS7jQWZKfAFJ+/8ZCBgYGBwVBDHsNvjOgmn7/xkKHpBAcDAwMDQ53FDxRNgQteQvyAzRnoAGYrI7KTYJ5Dd1LggpdwjSwwzyBrRHYGRDMHwtPIQQczCWYThM/BUGfxg6GJwfj/tXtnGZmwBR2ys67dO8sICwSUeCA2aQAABzZnPPSFwewAAAAASUVORK5CYII="
        case .gearGold:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAtklEQVR42o2SsRGDMAxFv3zMge9Spk2jYxGajOCKQagyAkWmoMzRUOKSO7JCBiAFJ/MNKaJO1pf8vmzBIa6X28p5nEfh3JmIhVNfY3is2RCrOxbZ4Sc+MzE3Cxemvs7EFhokoRWMYuLX8AYAVFqevBWGw+Km8wCAFgsqLZMfDbJ5+IVxDLtVGMkmHZE07JstzAw3MvvW7JNpx6vTINk0DYKm82jvC07vwKtjrDiPYkvI3uHfr/EFcPRkCgQSch0AAAAASUVORK5CYII="
        case .gearGreen:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAr0lEQVR42mNkQANaSsb/kfnX7p1lROYzwRQhK6zfm8tgOtEAxRCYPBOyIpjgtiuHURQja2ZElqjfm4uiGAZO51+AO40F2SkwxdfO3oEYYqyC4TdGdJOvnb3D8HXRFwYGBgYG7jgeFE2n8y9A/IDNGegAZisjspNgnkN30un8C3CNLDDPIGtEdgZMM0wdE3LQnc6/gGLa6fwLDF8XfYH4BT0ekIMO3WRYIKDEA7FJAwDXMGdSdA+P/QAAAABJRU5ErkJggg=="
        case .bookBlue:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAaUlEQVR42mNgIBEwMjAwMGgpGf8npPDavbOMKBr0Fi3FqfhSXDRcExOxTjly/giDlpLxfxZkwVgNWQyFi288RuGz4JPEBnDagEsz+TZcOnaa9Hg4cv4IToU2hjYM1+6dZWSECZASeSQBAEzEJw9wufuJAAAAAElFTkSuQmCC"
        case .bookGreen:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAaUlEQVR42mNgIBEwMjAwMGgpGf8npPDavbOMKBpMJxrgVHw6/wJcExOxTjly/giDlpLxfxZkQS8dWwyF264cRuGz4JPEBnDagEsz+TZcO3uH9Hg4cv4IToU2hjYM1+6dZWSECZASeSQBADCBJwnhZ2ccAAAAAElFTkSuQmCC"
        case .bookPurple:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAaUlEQVR42mNgIBEwMjAwMGgpGf8npPDavbOMKBoKPJfiVDxhezRcExOxTjly/giDlpLxfxZkQVMPWQyFp3c8RuGz4JPEBnDagEsz+TZcuHKO9Hg4cv4IToU2hjYM1+6dZWSECZASeSQBAGXxJy7MV2CJAAAAAElFTkSuQmCC"
        case .pickGrey:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAj0lEQVR42pWQsQ2DMBREn71IJJdunVXSZA1LaSPaKKwRyZVX8AChpaRComWDnwpEiHHg1XfvpFMssMYJK9quUeSwxkmISfphlH4YJcQkISZZS1Rp4V7XAFTez0v5OeBxPQvA6fL8Kmn+UHk/r1njRJfst9dbtV2jphKALoVzMn0k/GOeClu37w4fMm8+spcPw2tKR7GGOcoAAAAASUVORK5CYII="
        case .pickBlue:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAjklEQVR42mNkQAJaSsb/GdDAtXtnGZH5LMiK9RYtZYjVkGVgYGBgWHzjMUQiLvo/siZGfDboLVrKwMDAwHApLhpuEyMDDtAVZfKfgYGB4VzWEhRNTAwEwKW4aLhtWkrG/5nwmV627AzjtXtnGWGaGBgYGJjwKcZmGBMpijFMhmnABlBCkJBikkzGGSLEAgAuQkHnGHzpcgAAAABJRU5ErkJggg=="
        case .ingotGrey:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAdklEQVR42mNgoDVgxCWhpWT8H5l/7d5ZRpwKtZSM/z95/uH/k+cf/q9cf+A/smYWdBN3Hd3LwMDAwHD0xAW4IYHxyQwMCxn+X7t3lpEFphimEF3xpUvXUFzAgk0RusL1C+diasCnENnDLMQqxAhW5JDAGYR0AQDapT+P79i0jQAAAABJRU5ErkJggg=="
        case .ingotCopper:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAZklEQVR42mNgoDVgxCWhpWT8H5l/7d5ZRgYGBgYWXArPTI9kYGBgYHh8ch9D4IKXmDZgUwgD5288ZGg6wcFw7d5ZRhaYYphCbIqRAQs2RegKm05wYGrApxDmYRQNhBTi9DQuhfQDANoaNr4Ic8SlAAAAAElFTkSuQmCC"
        case .ingotGold:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAZklEQVR42mNgoDVgxCWhpWT8H5l/7d5ZRgYGBgYWXAqv7gtnYGBgYPh8bQWDRQ4jpg3YFMLAsROPGIqWyDNcu3eWkQWmGKYQm2JkwIJNEbrCoiXymBrwKYR5GEUDIYU4PY1LIf0AAPTaNUMAJjvBAAAAAElFTkSuQmCC"
        case .crystalBlue:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAfElEQVR42mNgwAK0lIz/aykZ/2cgBmgpGf/f+ubr/4gjN7BqYmIgETChm9596hCcr7doKQO6LVhtWHzjMQMDAwPDpWOnMeRYYCYT8hcDAwPDtXtnGZlgztBbtBS3jowCuPOI9jTMeUzIbiYplNA9iM3DDAwMDIzEeJoiAADOWTE1cI2S/AAAAABJRU5ErkJggg=="
        case .dustGrey:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAgUlEQVR42mNgGBpAS8n4v5aS8X+iFT95/uH/yvUHsGpiQle86+hehqMnLjAwMDAwBMYnM6BrYsGl2NrCACIRn8zAsJDh/7V7ZxkZGBgYGGGK63t74QphmhgYGBguXbrGwMDAwLB+4VyGa/fOMqI46dKla5g2oAFGZCfhCwyYk2gPAJWRN5TzLXDUAAAAAElFTkSuQmCC"
        case .dustRed:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAd0lEQVR42mNgGBpAS8n4v5aS8X9sckzYFJ/O8mVYp8zJgE0TEzbFj3fuYWBgYGDIZXqDoYkJl2JZdxcGR0VZDE2MMMXrlDnhCmGaGBgYGPbff8zAwMDAMPmfCMO1e2cZUZy0//5jFBuwAUZkJ+ELuWv3zjLSJ44AdSUvaUiqElIAAAAASUVORK5CYII="
        case .leverGrey:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAfElEQVR42mNgoDbQUjL+r6Vk/B/GZyGkOMGCkYGBgYFhAYPx/2v3zjIyEaX4xH+Ga/fOMjIwMDAwEXISsmKcGpBNRwdMpJiO4mnkkEC3Dca+du8sIyNMMKWoFK9f5vR1M1y7d5YRJVjv3rmLVbGyijKczYjPOegA3T9EAQBh2C/lZysZdQAAAABJRU5ErkJggg=="
        case .bucketBlue:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAfUlEQVR42mNgIBEwInO0lIz/Y1N07d5ZRgxBXIrR5RgJKUa3iQXGOXL+CEPW5YdYFU7TlWewMbRhYGBgYIBrsDG0YThy/ghWDTDFDAwMDEw4PQUFCxZvRPE4Ez43wxQjAyYGSoCWkvH/dx+/w3HflBX/0UOQkVB84PMfUQAAiwky58vVTx4AAAAASUVORK5CYII="
        case .saplingGreen:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAjUlEQVR42mNkQANaSsb/Yexr984yosuzoCuu35vLsO3KYYhAPsP/a/fOMsIMuXbvLCMTTsVI4qYTDeB8JmRJdMWmEw0Y6vfmoogxYTPl2tk7OA1BsQGmUMtYBUXsdP4FeACwwEMjnwESOsaomr8u+oJiAyO2YE2wgAgvOPEfI2iZGEgElGlAjmV8YiQBAFX7QsVp8hdfAAAAAElFTkSuQmCC"
        case .blockGrey:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAbElEQVR42mN88vzDfwYSAAsDAwPD0RMXiFJ86dI1BiYGBgYGawsDnIqsLQxQ5JkYSARMMCddunSN4dKlayjWI/PJtoEFxtDT04KbjMxHDxDybUC3CVuQkh9K2EIHPfxhgPHJ8w//p89aRrQNAJOdLgSxg3A0AAAAAElFTkSuQmCC"
        case .blockCopper:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAdUlEQVR42mP8trPnPwMJgIWBgYFh08L5cAFDDXmcis/feAjR4BefyPD45D4GBgYGBllzJ6yKYfJMDCQCFphudJNhJqID8mzAZuL5Gw9RAkHW3Inh/I35FNiADpBNptwP5288xIgwmB8YGPZhdxJCAQMOjRAAAAFkKN7zqlyRAAAAAElFTkSuQmCC"
        case .blockGold:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAiElEQVR42mP8/6DrPwMJgIWBgYFh57wuuICVhRxOxcdOPGJgQld07MQjhmMnHjHwakUw8GpFwPkwwMRAImCBMdyTylAkPl9bgeJEXq0IBoYTXWTacOzEIwYrhhVYFfBqRaDYSLIN8FBCDx28Gkj2A69WBNwPMLfCwt5dC1UD4/8HXf+RY5oQAABBQDLDEHlcBwAAAABJRU5ErkJggg=="
        case .blockBlue:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAhElEQVR42mPc+ubrfwYSABOMsfjGY4bFNx4z4OIzMDAwlM5bx8ACk4zVkIUrZGBgYLh07DSEj8sGYgELzDR0k/SsTFH4MBtJtoERFkroHkQ3mTI/MDAwwEOpdN46BgYGBobupCCMULp07DSZNiy+8RjuVljooMcHTJxx65uv/2HOIAYAAL3HPGbKrOYhAAAAAElFTkSuQmCC"
        case .blockPurple:
            "iVBORw0KGgoAAAANSUhEUgAAAAwAAAAMCAYAAABWdVznAAAAcElEQVR42mM8v/nrfwYSAAsDAwPD6R2P4QKmHrIoCmb3bEThM57f/PU/sgZ84MKVcwxMDCQCFphOGDDQMcLqNJgryLPBQMcIbgvMZFz+Is8GZLfDTIbZmFriT4VQwhYq6KEDk4cHK3LQ4oo0BgYGBgAVSjCv7nv7iQAAAABJRU5ErkJggg=="
        }
    }
}
