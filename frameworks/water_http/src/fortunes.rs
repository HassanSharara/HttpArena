use std::fmt::Arguments;
use std::io;
use std::io::Write;
use std::mem::MaybeUninit;

use bytes::BytesMut;
use sonic_rs::writer::*;
// use water_buffer::WaterBuffer;
use yarte::TemplateBytes;

use crate::buffers::{FortunesBytes, FortunesModels};
use crate::db::{self, DbConnectionPool};

pub struct Fortune<'a> {
    pub id: i32,
    pub message: &'a str,
}

#[derive(TemplateBytes)]
#[template(path = "fortunes.hbs")]
pub struct FortunesTemplate<'a> {
    pub fortunes: FortunesModels<'a>,
}

impl<'a> FortunesTemplate<'a> {
    /// Queries the fortunes and renders the page into a pooled buffer.
    /// `None` without a database or on a database error.
    pub async fn get_fortunes(pool: &DbConnectionPool) -> Option<FortunesBytes> {
        let mut buffer = FortunesBytes::with_capacity(32 * 1024);
        Self::write_into_buffer(pool, &mut buffer).await?;
        Some(buffer)
    }

    /// Queries the fortunes and renders the page into `buffer`.
    pub async fn write_into_buffer(
        pool: &DbConnectionPool,
        buffer: &mut FortunesBytes,
    ) -> Option<()> {
        // rows first: the models borrow from them, so they must be dropped last
        let rows = db::fortunes_from(pool).await?;

        let mut models = FortunesModels::with_capacity(rows.len());
        models.extend(rows.iter().map(|r| Fortune {
            id: r.get(0),
            message: r.get(1),
        }));
        models.push(
            Fortune {
                id:0,
                message:"Additional fortune added at request time"
            }
        );

        let template = FortunesTemplate { fortunes: models };
        let mut writer = BytesMuteWriter(&mut **buffer);
        let _ = template.write_call(&mut writer);
        Some(())
    }
}

// ----------------------------------------------------------------------
// BytesMuteWriter: zero-copy writer for a borrowed `BytesMut`
// ----------------------------------------------------------------------

pub struct BytesMuteWriter<'a>(pub &'a mut BytesMut);

/// Both writers only borrow their buffer, so yarte can't create one
/// (`with_capacity`) or turn it into a frozen value (`freeze`). Render with
/// `write_call` / `write_ccall`, not `call` / `ccall`.
impl<'a> yarte::Buffer for BytesMuteWriter<'a> {
    // nothing to hand back: the data stays in the borrowed `BytesMut`
    type Freeze = ();

    fn with_capacity(_capacity: usize) -> Self
    where
        Self: Sized,
    {
        unimplemented!("BytesMuteWriter borrows its buffer, use `write_call` instead of `call`")
    }

    #[inline(always)]
    fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    #[inline(always)]
    fn len(&self) -> usize {
        self.0.len()
    }

    #[inline(always)]
    unsafe fn extend_from_slice(&mut self, src: &[u8]) {
        self.0.extend_from_slice(src);
    }

    #[inline(always)]
    fn reserve(&mut self, additional: usize) {
        self.0.reserve(additional);
    }

    #[inline(always)]
    fn freeze(self) -> Self::Freeze {}

    /// marks `cnt` bytes, already written at `buf_ptr`, as part of the buffer
    #[inline(always)]
    unsafe fn advance(&mut self, cnt: usize) {
        unsafe { self.0.set_len(self.0.len() + cnt) }
    }

    /// pointer to the first unused byte, where yarte writes after a `reserve`
    #[inline(always)]
    unsafe fn buf_ptr(&mut self) -> *mut u8 {
        unsafe { self.0.as_mut_ptr().add(self.0.len()) }
    }
}

impl Write for BytesMuteWriter<'_> {
    #[inline(always)]
    fn write(&mut self, src: &[u8]) -> Result<usize, io::Error> {
        self.0.extend_from_slice(src);
        Ok(src.len())
    }

    #[inline(always)]
    fn flush(&mut self) -> Result<(), io::Error> {
        Ok(())
    }
}

impl std::fmt::Write for BytesMuteWriter<'_> {
    #[inline(always)]
    fn write_str(&mut self, s: &str) -> std::fmt::Result {
        self.0.extend_from_slice(s.as_bytes());
        Ok(())
    }

    #[inline(always)]
    fn write_char(&mut self, c: char) -> std::fmt::Result {
        let mut buf = [0u8; 4];
        self.0.extend_from_slice(c.encode_utf8(&mut buf).as_bytes());
        Ok(())
    }

    #[inline(always)]
    fn write_fmt(&mut self, args: Arguments<'_>) -> std::fmt::Result {
        std::fmt::write(self, args)
    }
}

impl WriteExt for BytesMuteWriter<'_> {
    #[inline(always)]
    fn reserve_with(&mut self, additional: usize) -> Result<&mut [MaybeUninit<u8>], io::Error> {
        self.0.reserve(additional);
        unsafe {
            let ptr = self.0.as_mut_ptr().add(self.0.len()) as *mut MaybeUninit<u8>;
            Ok(std::slice::from_raw_parts_mut(ptr, additional))
        }
    }

    #[inline(always)]
    unsafe fn flush_len(&mut self, additional: usize) -> io::Result<()> {
        unsafe { self.0.set_len(self.0.len() + additional) };
        Ok(())
    }
}

// ----------------------------------------------------------------------
// WaterMutWriter: zero-copy writer for a borrowed `WaterBuffer`
// ----------------------------------------------------------------------

// pub struct WaterMutWriter<'a>(pub &'a mut WaterBuffer<u8>);
//
// impl<'a> yarte::Buffer for WaterMutWriter<'a> {
//     type Freeze = ();
//
//     fn with_capacity(_capacity: usize) -> Self
//     where
//         Self: Sized,
//     {
//         unimplemented!("WaterMutWriter borrows its buffer, use `write_call` instead of `call`")
//     }
//
//     #[inline(always)]
//     fn is_empty(&self) -> bool {
//         self.0.len() == 0
//     }
//
//     #[inline(always)]
//     fn len(&self) -> usize {
//         self.0.len()
//     }
//
//     #[inline(always)]
//     unsafe fn extend_from_slice(&mut self, src: &[u8]) {
//         self.0.extend_from_slice(src);
//     }
//
//     #[inline(always)]
//     fn reserve(&mut self, additional: usize) {
//         self.0.reserve(additional);
//     }
//
//     #[inline(always)]
//     fn freeze(self) -> Self::Freeze {}
//
//     /// marks `cnt` bytes, already written at `buf_ptr`, as part of the buffer.
//     /// Assumes `advance_mut(cnt)` moves the length forward BY `cnt`, like
//     /// `bytes::BufMut::advance_mut`.
//     #[inline(always)]
//     unsafe fn advance(&mut self, cnt: usize) {
//         self.0.advance_mut(cnt);
//     }
//
//     #[inline(always)]
//     unsafe fn buf_ptr(&mut self) -> *mut u8 {
//         unsafe { self.0.as_mut_ptr().add(self.0.len()) }
//     }
// }
//
// impl Write for WaterMutWriter<'_> {
//     #[inline(always)]
//     fn write(&mut self, src: &[u8]) -> Result<usize, io::Error> {
//         self.0.extend_from_slice(src);
//         Ok(src.len())
//     }
//
//     #[inline(always)]
//     fn flush(&mut self) -> Result<(), io::Error> {
//         Ok(())
//     }
// }
//
// impl std::fmt::Write for WaterMutWriter<'_> {
//     #[inline(always)]
//     fn write_str(&mut self, s: &str) -> std::fmt::Result {
//         self.0.extend_from_slice(s.as_bytes());
//         Ok(())
//     }
//
//     #[inline(always)]
//     fn write_char(&mut self, c: char) -> std::fmt::Result {
//         let mut buf = [0u8; 4];
//         self.0
//             .extend_from_slice(c.encode_utf8(&mut buf).as_bytes());
//         Ok(())
//     }
//
//     #[inline(always)]
//     fn write_fmt(&mut self, args: Arguments<'_>) -> std::fmt::Result {
//         std::fmt::write(self, args)
//     }
// }
//
// impl WriteExt for WaterMutWriter<'_> {
//     #[inline(always)]
//     fn reserve_with(
//         &mut self,
//         additional: usize,
//     ) -> Result<&mut [MaybeUninit<u8>], io::Error> {
//         self.0.reserve(additional);
//
//         unsafe {
//             let ptr = self.0.as_mut_ptr().add(self.0.len()) as *mut MaybeUninit<u8>;
//             Ok(std::slice::from_raw_parts_mut(ptr, additional))
//         }
//     }
//
//     #[inline(always)]
//     unsafe fn flush_len(&mut self, additional: usize) -> io::Result<()> {
//         self.0.advance_mut(self.0.len() + additional);
//         Ok(())
//     }
// }