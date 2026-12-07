// SPDX-License-Identifier: GPL-3.0-or-later
// libjpeg calls with errors caught by setjmp; see jpeg_c.h for why.

#include <setjmp.h>
#include <stdio.h>
#include <stdlib.h>

#include <jpeglib.h>

#include "jpeg_c.h"

#define BYTES_PER_PIXEL 4

struct error_trap {
	struct jpeg_error_mgr manager;
	jmp_buf escape;
};

// Jumps back to the setjmp of the call that made the error.
static void trap_error(j_common_ptr info)
{
	struct error_trap *trap = (struct error_trap *)info->err;
	longjmp(trap->escape, 1);
}

// Warnings (a truncated file, a bad marker) are not worth a line on stderr.
static void ignore_warning(j_common_ptr info, int level)
{
	(void)info;
	(void)level;
}

static void ignore_message(j_common_ptr info)
{
	(void)info;
}

static void install_trap(struct jpeg_error_mgr **slot, struct error_trap *trap)
{
	*slot = jpeg_std_error(&trap->manager);
	trap->manager.error_exit = trap_error;
	trap->manager.emit_message = ignore_warning;
	trap->manager.output_message = ignore_message;
}

int ryoku_jpeg_read_size(const uint8_t *bytes, size_t length, uint32_t *width, uint32_t *height)
{
	struct jpeg_decompress_struct info;
	struct error_trap trap;
	install_trap(&info.err, &trap);
	if (setjmp(trap.escape)) {
		jpeg_destroy_decompress(&info);
		return -1;
	}
	jpeg_create_decompress(&info);
	jpeg_mem_src(&info, bytes, length);
	jpeg_read_header(&info, TRUE);
	*width = info.image_width;
	*height = info.image_height;
	jpeg_destroy_decompress(&info);
	return 0;
}

int ryoku_jpeg_decode_rgba(const uint8_t *bytes, size_t length, uint8_t *rgba, size_t capacity)
{
	struct jpeg_decompress_struct info;
	struct error_trap trap;
	install_trap(&info.err, &trap);
	if (setjmp(trap.escape)) {
		jpeg_destroy_decompress(&info);
		return -1;
	}
	jpeg_create_decompress(&info);
	jpeg_mem_src(&info, bytes, length);
	jpeg_read_header(&info, TRUE);
	info.out_color_space = JCS_EXT_RGBA;
	size_t row_bytes = (size_t)info.image_width * BYTES_PER_PIXEL;
	if (row_bytes * info.image_height > capacity) {
		jpeg_destroy_decompress(&info);
		return -1;
	}
	jpeg_start_decompress(&info);
	while (info.output_scanline < info.output_height) {
		JSAMPROW row = rgba + (size_t)info.output_scanline * row_bytes;
		jpeg_read_scanlines(&info, &row, 1);
	}
	jpeg_finish_decompress(&info);
	jpeg_destroy_decompress(&info);
	return 0;
}

int ryoku_jpeg_encode_rgba(const uint8_t *rgba, uint32_t width, uint32_t height, int quality, uint8_t **out, size_t *out_length)
{
	struct jpeg_compress_struct info;
	struct error_trap trap;
	unsigned char *buffer = NULL;
	unsigned long buffer_length = 0;
	install_trap(&info.err, &trap);
	if (setjmp(trap.escape)) {
		jpeg_destroy_compress(&info);
		free(buffer);
		return -1;
	}
	jpeg_create_compress(&info);
	jpeg_mem_dest(&info, &buffer, &buffer_length);
	info.image_width = width;
	info.image_height = height;
	info.input_components = BYTES_PER_PIXEL;
	info.in_color_space = JCS_EXT_RGBA;
	jpeg_set_defaults(&info);
	jpeg_set_quality(&info, quality, TRUE);
	jpeg_start_compress(&info, TRUE);
	while (info.next_scanline < info.image_height) {
		JSAMPROW row = (JSAMPROW)(rgba + (size_t)info.next_scanline * width * BYTES_PER_PIXEL);
		jpeg_write_scanlines(&info, &row, 1);
	}
	jpeg_finish_compress(&info);
	jpeg_destroy_compress(&info);
	*out = buffer;
	*out_length = buffer_length;
	return 0;
}

void ryoku_jpeg_free(uint8_t *buffer)
{
	free(buffer);
}
