"""ThriftLine product catalog seeder.

Reads `products_seed_data.json` and local images under `product_images/`,
validates all schema and marketplace constraints, generates an idempotent SQL
seed file (`002_seed_products.sql`), and optionally uploads images to the
linked Supabase Storage `product-images` bucket via the Supabase CLI.

Usage:
  python supabase/seed/seed_products.py
  python supabase/seed/seed_products.py --upload-images --verify-urls
"""

from __future__ import annotations

import argparse
import json
import random
import shutil
import subprocess
import urllib.request
import uuid
from pathlib import Path
from typing import Any

SEED_DIR = Path(__file__).resolve().parent
REPO_ROOT = SEED_DIR.parents[1]
DATA_FILE = SEED_DIR / "products_seed_data.json"
IMAGES_DIR = SEED_DIR / "product_images"
SQL_OUT_FILE = SEED_DIR / "002_seed_products.sql"

MAX_IMAGE_BYTES = 5_242_880
ALLOWED_CONDITIONS = {"new", "like_new", "good", "fair", "poor"}
ALLOWED_CATEGORIES = {
    "Accessories",
    "Bags",
    "Bottoms",
    "Dresses",
    "Formal",
    "Others",
    "Outerwear",
    "Shoes",
    "Streetwear",
    "Tops",
    "Vintage",
}
UUID_NAMESPACE = uuid.UUID("6ba7b810-9dad-11d1-80b4-00c04fd430c8")

# Exact shipping distribution targets:
#   50 products -> 30 paid (PHP 1-3), 20 free (PHP 0)
#   Batch half (25) -> 15 paid (PHP 1-3), 10 free (PHP 0)
HALF_SIZE = 25
HALF_PAID_SHIPPING_COUNT = 15
HALF_FREE_SHIPPING_COUNT = 10
FINAL_TOTAL_PRODUCTS = 50
FINAL_PAID_SHIPPING_COUNT = 30
FINAL_FREE_SHIPPING_COUNT = 20

RANDOM_SEED_FIRST_HALF = 20261211
RANDOM_SEED_SECOND_HALF = 20261212


def detect_mime_and_ext(image_path: Path) -> tuple[str, str]:
    """Validate image magic bytes and return (content_type, storage_ext)."""
    raw = image_path.read_bytes()
    if len(raw) == 0 or len(raw) > MAX_IMAGE_BYTES:
        raise ValueError(
            f"{image_path.name}: size {len(raw)} bytes must be 1..{MAX_IMAGE_BYTES}"
        )
    if raw[:3] == b"\xff\xd8\xff":
        return ("image/jpeg", ".jpg")
    if raw[:4] == b"\x89PNG":
        return ("image/png", ".png")
    if len(raw) >= 12 and raw[:4] == b"RIFF" and raw[8:12] == b"WEBP":
        return ("image/webp", ".webp")
    raise ValueError(f"{image_path.name}: unsupported image format (JPEG/PNG/WebP only)")


def sql_literal(value: Any) -> str:
    """Escape a Python value safely for PostgreSQL SQL literals."""
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "TRUE" if value else "FALSE"
    if isinstance(value, (int, float)):
        return str(value)
    text = str(value).replace("'", "''")
    return f"'{text}'"


def _allocate_chunk(chunk_len: int, seed: int) -> list[tuple[int, int, str, int, bool]]:
    """Deterministically allocate (price, stock, shipping_mode, shipping_fee, show_location) for a 25-item chunk."""
    if chunk_len != HALF_SIZE:
        raise ValueError(f"Expected 25 items per half-chunk, got {chunk_len}")

    rng = random.Random(seed)
    shipping_modes = ["fixed_fee"] * HALF_PAID_SHIPPING_COUNT + ["free"] * HALF_FREE_SHIPPING_COUNT
    rng.shuffle(shipping_modes)

    on_count = round(chunk_len * 0.6)
    location_flags = [True] * on_count + [False] * (chunk_len - on_count)
    rng.shuffle(location_flags)

    allocated: list[tuple[int, int, str, int, bool]] = []
    for i in range(chunk_len):
        price = rng.randint(1, 5)
        stock = rng.randint(1, 3)
        mode = shipping_modes[i]
        fee = rng.randint(1, 3) if mode == "fixed_fee" else 0
        allocated.append((price, stock, mode, fee, location_flags[i]))
    return allocated


def build_seeded_records(data: dict[str, Any]) -> list[dict[str, Any]]:
    """Enrich product definitions with deterministic IDs, pricing, stock, location, and shipping."""
    seller_email = data["seller_email"].strip()
    seller_id = data["seller_id"].strip()
    base_url = data["storage_base_url"].rstrip("/")
    raw_items = data["products"]

    count = len(raw_items)
    if count == HALF_SIZE:
        allocations = _allocate_chunk(HALF_SIZE, RANDOM_SEED_FIRST_HALF)
    elif count == FINAL_TOTAL_PRODUCTS:
        allocations = (
            _allocate_chunk(HALF_SIZE, RANDOM_SEED_FIRST_HALF)
            + _allocate_chunk(HALF_SIZE, RANDOM_SEED_SECOND_HALF)
        )
    else:
        raise ValueError(
            f"Expected 25 (partial) or 50 (final) products, got {count}"
        )

    records: list[dict[str, Any]] = []
    seen_names: set[str] = set()
    seen_images: set[str] = set()

    for idx, item in enumerate(raw_items):
        name = item["name"].strip()
        desc = item["description"].strip()
        category = item["category"].strip()
        condition = item["condition"].strip()
        brand = item.get("brand")
        size = item.get("size")
        color = item.get("color")
        image_name = item["image"].strip()

        if not (1 <= len(name) <= 100):
            raise ValueError(f"Item {idx + 1}: name length {len(name)} out of range 1..100")
        if not (20 <= len(desc) <= 2000):
            raise ValueError(
                f"Item {idx + 1}: description length {len(desc)} out of range 20..2000"
            )
        if category not in ALLOWED_CATEGORIES:
            raise ValueError(f"Item {idx + 1}: invalid category {category!r}")
        if condition not in ALLOWED_CONDITIONS:
            raise ValueError(f"Item {idx + 1}: invalid condition {condition!r}")
        if name.lower() in seen_names:
            raise ValueError(f"Duplicate product name: {name!r}")
        if image_name in seen_images:
            raise ValueError(f"Duplicate image filename: {image_name!r}")

        seen_names.add(name.lower())
        seen_images.add(image_name)

        image_path = IMAGES_DIR / image_name
        if not image_path.is_file():
            raise FileNotFoundError(f"Missing image file: {image_path}")
        content_type, ext = detect_mime_and_ext(image_path)

        product_id = str(
            uuid.uuid5(UUID_NAMESPACE, f"thriftline:seed:{seller_email}:{image_name}")
        )
        storage_path = f"{seller_id}/{product_id}/0{ext}"
        image_url = f"{base_url}/{storage_path}"

        price, stock, shipping_mode, shipping_fee, show_location = allocations[idx]

        records.append(
            {
                "index": item["index"],
                "product_id": product_id,
                "seller_id": seller_id,
                "name": name,
                "description": desc,
                "category": category,
                "condition": condition,
                "brand": brand.strip() if isinstance(brand, str) and brand.strip() else None,
                "size": size.strip() if isinstance(size, str) and size.strip() else None,
                "color": color.strip() if isinstance(color, str) and color.strip() else None,
                "listing_type": "fixed_price",
                "price": price,
                "quantity_available": stock,
                "show_item_location": show_location,
                "shipping_mode": shipping_mode,
                "shipping_fee": shipping_fee,
                "status": "active",
                "image_file": image_path,
                "content_type": content_type,
                "storage_path": storage_path,
                "image_url": image_url,
            }
        )

    if count == FINAL_TOTAL_PRODUCTS:
        paid = sum(1 for r in records if r["shipping_mode"] == "fixed_fee")
        free = sum(1 for r in records if r["shipping_mode"] == "free")
        if paid != FINAL_PAID_SHIPPING_COUNT or free != FINAL_FREE_SHIPPING_COUNT:
            raise AssertionError(
                f"Shipping distribution mismatch: paid={paid}, free={free}"
            )

    return records


def generate_sql(seller_email: str, records: list[dict[str, Any]]) -> str:
    """Build an idempotent set-based SQL script for products and product_images."""
    value_rows: list[str] = []
    for rec in records:
        pid = sql_literal(rec["product_id"])
        cat_name = sql_literal(rec["category"])
        name = sql_literal(rec["name"])
        desc = sql_literal(rec["description"])
        brand = sql_literal(rec["brand"])
        size = sql_literal(rec["size"])
        color = sql_literal(rec["color"])
        cond = sql_literal(rec["condition"])
        price = f"{rec['price']:.2f}"
        stock = str(rec["quantity_available"])
        show_loc = sql_literal(rec["show_item_location"])
        ship_mode = sql_literal(rec["shipping_mode"])
        ship_fee = f"{rec['shipping_fee']:.2f}"
        img_url = sql_literal(rec["image_url"])
        value_rows.append(
            f"      ({pid}::uuid, {cat_name}, {name}, {desc}, {brand}, {size}, {color}, "
            f"{cond}::public.product_condition_enum, {price}, {stock}, "
            f"{show_loc}, {ship_mode}::public.listing_shipping_mode, "
            f"{ship_fee}, {img_url})"
        )

    values_sql = ",\n".join(value_rows)

    lines: list[str] = [
        "-- ThriftLine — Product catalog seed data (auto-generated by seed_products.py)",
        "--",
        f"-- Target seller: {seller_email}",
        f"-- Product count: {len(records)}",
        "-- Fixed Price only, PHP 1-5, stock 1-3, exact paid/free shipping split.",
        "",
        "DO $$",
        "DECLARE",
        f"  v_seller_email CONSTANT text := {sql_literal(seller_email)};",
        "  v_seller_id uuid;",
        "  v_public_location text;",
        "  v_inserted_count integer;",
        "BEGIN",
        "  -- Allow seeding > 10 active listings for this seller inside this transaction.",
        "  PERFORM set_config('thriftline.skip_seller_listing_limit', 'on', true);",
        "",
        "  SELECT u.user_id INTO v_seller_id",
        "  FROM public.users u",
        "  JOIN auth.users a ON a.id = u.user_id",
        "  WHERE lower(a.email) = lower(v_seller_email)",
        "    AND u.role IN ('seller'::public.user_role_enum, 'admin'::public.user_role_enum, 'super_admin'::public.user_role_enum)",
        "    AND u.account_status = 'active'::public.account_status_enum;",
        "",
        "  IF v_seller_id IS NULL THEN",
        "    RAISE EXCEPTION 'Target seller account % not found or not active seller.', v_seller_email;",
        "  END IF;",
        "",
        "  v_public_location := public.format_public_item_location(v_seller_id);",
        "",
        "  CREATE TEMP TABLE IF NOT EXISTS seed_product_rows (",
        "    product_id uuid PRIMARY KEY,",
        "    category_name text NOT NULL,",
        "    name varchar NOT NULL,",
        "    description text NOT NULL,",
        "    brand varchar,",
        "    size varchar,",
        "    color varchar,",
        "    condition public.product_condition_enum NOT NULL,",
        "    price numeric(12, 2) NOT NULL,",
        "    quantity_available integer NOT NULL,",
        "    show_item_location boolean NOT NULL,",
        "    shipping_mode public.listing_shipping_mode NOT NULL,",
        "    shipping_fee numeric(12, 2) NOT NULL,",
        "    image_url text NOT NULL",
        "  ) ON COMMIT DROP;",
        "",
        "  DELETE FROM seed_product_rows WHERE TRUE;",
        "",
        "  INSERT INTO seed_product_rows (",
        "    product_id, category_name, name, description, brand, size, color,",
        "    condition, price, quantity_available, show_item_location,",
        "    shipping_mode, shipping_fee, image_url",
        "  ) VALUES",
        values_sql + ";",
        "",
        "  IF EXISTS (",
        "    SELECT 1",
        "    FROM seed_product_rows s",
        "    LEFT JOIN public.categories c ON c.category_name = s.category_name",
        "    WHERE c.category_id IS NULL",
        "  ) THEN",
        "    RAISE EXCEPTION 'One or more categories in seed data were not found in public.categories.';",
        "  END IF;",
        "",
        "  INSERT INTO public.products (",
        "    product_id, seller_id, category_id, name, description, brand, size, color,",
        "    condition, listing_type, price, quantity_available,",
        "    location, show_item_location, shipping_mode, shipping_fee,",
        "    status, boosted",
        "  )",
        "  SELECT",
        "    s.product_id,",
        "    v_seller_id,",
        "    c.category_id,",
        "    s.name,",
        "    s.description,",
        "    s.brand,",
        "    s.size,",
        "    s.color,",
        "    s.condition,",
        "    'fixed_price'::public.listing_type_enum,",
        "    s.price,",
        "    s.quantity_available,",
        "    CASE WHEN s.show_item_location THEN v_public_location ELSE NULL END,",
        "    s.show_item_location,",
        "    s.shipping_mode,",
        "    s.shipping_fee,",
        "    'active'::public.product_status_enum,",
        "    FALSE",
        "  FROM seed_product_rows s",
        "  JOIN public.categories c ON c.category_name = s.category_name",
        "  ON CONFLICT (product_id) DO UPDATE SET",
        "    seller_id = EXCLUDED.seller_id,",
        "    category_id = EXCLUDED.category_id,",
        "    name = EXCLUDED.name,",
        "    description = EXCLUDED.description,",
        "    brand = EXCLUDED.brand,",
        "    size = EXCLUDED.size,",
        "    color = EXCLUDED.color,",
        "    condition = EXCLUDED.condition,",
        "    listing_type = EXCLUDED.listing_type,",
        "    price = EXCLUDED.price,",
        "    quantity_available = EXCLUDED.quantity_available,",
        "    location = EXCLUDED.location,",
        "    show_item_location = EXCLUDED.show_item_location,",
        "    shipping_mode = EXCLUDED.shipping_mode,",
        "    shipping_fee = EXCLUDED.shipping_fee,",
        "    status = EXCLUDED.status;",
        "",
        "  GET DIAGNOSTICS v_inserted_count = ROW_COUNT;",
        f"  IF v_inserted_count <> {len(records)} THEN",
        f"    RAISE EXCEPTION 'Expected {len(records)} upserted products, got %', v_inserted_count;",
        "  END IF;",
        "",
        "  DELETE FROM public.product_images pi",
        "  USING seed_product_rows s",
        "  WHERE pi.product_id = s.product_id;",
        "",
        "  INSERT INTO public.product_images (",
        "    product_id, image_url, is_primary, display_order",
        "  )",
        "  SELECT",
        "    s.product_id,",
        "    s.image_url,",
        "    TRUE,",
        "    0",
        "  FROM seed_product_rows s;",
        "END $$;",
        "",
    ]
    return "\n".join(lines)


def upload_images(records: list[dict[str, Any]], *, force: bool = False) -> None:
    """Upload all product images to Supabase Storage bucket `product-images`."""
    supabase_bin = shutil.which("supabase")
    if not supabase_bin:
        raise RuntimeError("`supabase` CLI was not found on PATH.")

    total = len(records)
    for i, rec in enumerate(records, start=1):
        src = rec["image_file"].relative_to(REPO_ROOT).as_posix()
        dst = f"ss:///product-images/{rec['storage_path']}"
        if force:
            subprocess.run(
                [supabase_bin, "storage", "rm", dst, "--experimental"],
                cwd=REPO_ROOT,
                capture_output=True,
                text=True,
            )
        cmd = [
            supabase_bin,
            "storage",
            "cp",
            src,
            dst,
            "--experimental",
            "--content-type",
            rec["content_type"],
        ]
        result = subprocess.run(
            cmd,
            cwd=REPO_ROOT,
            capture_output=True,
            text=True,
        )
        combined = f"{result.stdout}\n{result.stderr}"
        if result.returncode != 0:
            if "KeyAlreadyExists" in combined or "already exists" in combined.lower():
                print(f"[{i}/{total}] Already exists {dst}")
                continue
            raise RuntimeError(
                f"Upload failed for {rec['image_file'].name} -> {dst}:\n{combined}"
            )
        print(f"[{i}/{total}] Uploaded {rec['image_file'].name} -> {dst}")


def verify_image_urls(records: list[dict[str, Any]]) -> None:
    """Verify every public storage image URL responds with HTTP 200."""
    for rec in records:
        url = rec["image_url"]
        req = urllib.request.Request(url, method="HEAD")
        with urllib.request.urlopen(req, timeout=15) as resp:
            ctype = resp.headers.get("Content-Type", "")
            if resp.status != 200 or not ctype.startswith("image/"):
                raise RuntimeError(
                    f"URL check failed for #{rec['index']} ({url}): status={resp.status}, content-type={ctype}"
                )
    print(f"Verified HTTP 200 image/* for all {len(records)} image URLs.")


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate and run ThriftLine product seed")
    parser.add_argument(
        "--upload-images",
        action="store_true",
        help="Upload images to Supabase Storage product-images bucket",
    )
    parser.add_argument(
        "--force-upload",
        action="store_true",
        help="Delete and re-upload existing storage objects",
    )
    parser.add_argument(
        "--verify-urls",
        action="store_true",
        help="Verify all public storage image URLs return HTTP 200",
    )
    args = parser.parse_args()

    data = json.loads(DATA_FILE.read_text(encoding="utf-8"))
    records = build_seeded_records(data)
    sql = generate_sql(data["seller_email"], records)
    SQL_OUT_FILE.write_text(sql, encoding="utf-8")

    paid = sum(1 for r in records if r["shipping_mode"] == "fixed_fee")
    free = sum(1 for r in records if r["shipping_mode"] == "free")
    loc_on = sum(1 for r in records if r["show_item_location"])
    loc_off = len(records) - loc_on

    print(f"Generated {SQL_OUT_FILE} for {len(records)} products.")
    print(f"Shipping distribution: paid (PHP 1-3) = {paid}, free (PHP 0) = {free}")
    print(f"Item location: ON = {loc_on}, OFF = {loc_off}")

    if args.upload_images:
        upload_images(records, force=args.force_upload)
    if args.verify_urls:
        verify_image_urls(records)


if __name__ == "__main__":
    main()
