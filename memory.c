/*
 * Copyright (c) 2021-26, Kalopa Robotics Limited.  All rights reserved.
 *
 * Redistribution and use in source and binary forms, with or without
 * modification, are permitted provided that the following conditions
 * are met:
 *
 * 1. Redistributions of source code must retain the above copyright
 *    notice, this list of conditions and the following disclaimer.
 *
 * 2. Redistributions in binary form must reproduce the above
 *    copyright notice, this list of conditions and the following
 *    disclaimer in the documentation and/or other materials provided
 *    with the distribution.
 *
 * 3. Neither the name of the copyright holder nor the names of its
 *    contributors may be used to endorse or promote products derived
 *    from this software without specific prior written permission.
 *
 * THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
 * "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT
 * NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
 * FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT
 * SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY
 * DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
 * DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE
 * GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS
 * INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
 * WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING
 * NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
 * THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
 */
#include <stdio.h>
#include <unistd.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

#include "kprog.h"

unsigned char	file_image[FLASH_SIZE];
unsigned char	device_image[FLASH_SIZE];

void		mem_callback(char *);

/*
 * Initialize memory images
 */
void
memory_init()
{
	memset((void *)file_image, 0xff, FLASH_SIZE);
	memset((void *)device_image, 0xff, FLASH_SIZE);
}

/*
 * Make sure the HEX file image fits inside the device flash. This can
 * only be done once we know the device layout, which is after we've
 * talked to the bootstrap code.
 */
void
image_check()
{
	int i;

	for (i = flash_size; i < FLASH_SIZE; i++) {
		if (file_image[i] != 0xff) {
			fprintf(stderr, "kprog: HEX file has data at %04x, beyond the end of the %dK device flash.\n",
						i, flash_size / 1024);
			exit(1);
		}
	}
}

/*
 * Is this block of the HEX file empty (all 0xff)?
 */
static int
file_block_empty(int blkno)
{
	int i;
	unsigned char *memp = &file_image[blkno * BLOCK_SIZE];

	for (i = 0; i < BLOCK_SIZE; i++)
		if (*memp++ != 0xff)
			return(0);
	return(1);
}

/*
 * Does this block of the device differ from the HEX file?
 */
static int
block_differs(int blkno)
{
	int off = blkno * BLOCK_SIZE;

	return(memcmp(&file_image[off], &device_image[off], BLOCK_SIZE) != 0);
}

/*
 * Read back the given blocks from the device, and make sure they now
 * match the HEX file. Pages are 256 bytes, blocks 128, so one dump may
 * cover two of them.
 */
static void
verify_blocks(unsigned char *which)
{
	int blkno, lastpage = -1, nbad = 0;

	for (blkno = 0; blkno < (flash_size / BLOCK_SIZE); blkno++) {
		if (!which[blkno])
			continue;
		if ((blkno * BLOCK_SIZE / PAGE_SIZE) != lastpage) {
			lastpage = blkno * BLOCK_SIZE / PAGE_SIZE;
			device_load_page(lastpage);
		}
		if (block_differs(blkno)) {
			fprintf(stderr, "kprog: verify failed for block %02X.\n", blkno);
			nbad++;
		}
	}
	if (nbad > 0) {
		fprintf(stderr, "kprog: %d block(s) failed to verify.\n", nbad);
		exit(1);
	}
}

/*
 * Compare the HEX file with the device, and reprogram (then verify)
 * whatever has changed. Returns the number of blocks reprogrammed.
 *
 * Where the bootstrap lives at the bottom of flash (the tinyAVR), it
 * runs the application only if the application's reset vector isn't
 * erased. So if anything at all needs to change, erase the block
 * holding that vector first and program it last, once everything else
 * has been written and verified. If the update is cut short, the
 * device is left sitting in the bootstrap code rather than running
 * half an application, and kprog can simply be run again.
 */
int
image_compare()
{
	int blkno, nblocks = 0, nskipped = 0, vecblk = -1, vecprog = 0;
	unsigned char todo[BLOCK_COUNT];

	printf("Checking block differences.\n");
	memset(todo, 0, sizeof(todo));
	for (blkno = 0; blkno < (flash_size / BLOCK_SIZE); blkno++) {
		if (!block_differs(blkno))
			continue;
		if (boot_block(blkno)) {
			/*
			 * The HEX file for the application usually has nothing
			 * here at all - only complain if it does.
			 */
			if (!file_block_empty(blkno))
				nskipped++;
			continue;
		}
		todo[blkno] = 1;
		nblocks++;
	}
	if (nskipped > 0)
		printf("WARNING: the HEX file has %d block(s) of data in the bootstrap area, which cannot be reprogrammed.\n", nskipped);
	if (nblocks == 0) {
		printf("Device is already up to date.\n");
		return(0);
	}
	if (boot_start == 0 && boot_count < (flash_size / BLOCK_SIZE)) {
		vecblk = boot_count;
		vecprog = !file_block_empty(vecblk);
		if (!todo[vecblk] && vecprog)
			nblocks++;
		/*
		 * Erase the vector block now; reprogram it at the end, unless
		 * the new image really does leave it empty.
		 */
		if (todo[vecblk] || vecprog) {
			printf("Erasing block %02X (application reset vector) until the update is complete.\n", vecblk);
			erase_block(vecblk);
			memset(&device_image[vecblk * BLOCK_SIZE], 0xff, BLOCK_SIZE);
		}
		todo[vecblk] = 0;
	}
	for (blkno = 0; blkno < (flash_size / BLOCK_SIZE); blkno++)
		if (todo[blkno])
			reprogram_block(blkno);
	printf("Verifying...\n");
	verify_blocks(todo);
	if (vecprog) {
		reprogram_block(vecblk);
		memset(todo, 0, sizeof(todo));
		todo[vecblk] = 1;
		verify_blocks(todo);
	}
	printf("Reprogrammed and verified %d block(s).\n", nblocks);
	return(nblocks);
}

/*
 * Load the local image memory from the device.
 */
void
device_load()
{
	int i;

	printf("Load flash image into local memory.\n");
	for (i = 0; i < (flash_size / PAGE_SIZE); i++) {
		device_load_page(i);
		putchar('.');
		fflush(stdout);
	}
	putchar('\n');
}

/*
 * Read one 256-byte page of flash from the device into device_image.
 */
void
device_load_page(int pageno)
{
	char cmdbuffer[8];

	sprintf(cmdbuffer, "D%02X", pageno);
	serial_send(cmdbuffer);
	prompt_wait(mem_callback);
}

/*
 * Callback from serial code after a memory dump command.
 * P0050 0C 94 34 00 0C 94 34 00 0C 94 34 00 0C 94 34 00
 */
void
mem_callback(char *linep)
{
	int addr;

	if (*linep++ != 'P')
		return;
	addr = get_hex_bytes(linep, 4);
	linep += 4;
	while (*linep != '\0') {
		while (isspace(*linep))
			linep++;
		if (*linep == '\0')
			break;
		if (addr >= FLASH_SIZE) {
			fprintf(stderr, "kprog: device dump address %04x out of range.\n", addr);
			exit(1);
		}
		device_image[addr++] = get_hex_bytes(linep, 2);
		linep += 2;
	}
}

/*
 * Hex dump of image memory.
 */
void
hexdump(char *imagep, int size)
{
	int i, j, k, n, same, didstars = 0;
	char lastline[16];

	for (i = 0; size > 0;) {
		if ((n = size) > 16)
			n = 16;
		same = 0;
		if (i > 0 && size > 16) {
			same = 1;
			for (j = 0; j < 16; j++) {
				if (imagep[j] != lastline[j]) {
					same = 0;
					break;
				}
			}
		}
		memcpy(lastline, imagep, n);
		if (same) {
			if (!didstars)
				printf("      *\n");
			didstars = 1;
		} else {
			didstars = 0;
			printf("%04x ", i);
			for (j = 0; j < n; j++) {
				if (j == 8)
					putchar(' ');
				printf(" %02x", imagep[j]);
			}
			printf("  *");
			for (j = 0; j < n; j++) {
				if ((k = imagep[j] & 0x7f) < 0x20 || k > 0x7e)
					k = '.';
				putchar(k);
			}
			printf("*\n");
		}
		imagep += n;
		i += n;
		size -= n;
	}
}
