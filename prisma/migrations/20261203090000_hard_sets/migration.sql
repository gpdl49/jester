CREATE TABLE "hard_sets" (
    "id" UUID NOT NULL PRIMARY KEY,
    "uploader_id" UUID NOT NULL,
    "panel_count" INTEGER NOT NULL CHECK ("panel_count" BETWEEN 2 AND 20),
    "ready_at" TIMESTAMP(3)
);

ALTER TABLE "uploads"
    ADD COLUMN "hard_set_id" UUID REFERENCES "hard_sets" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    ADD COLUMN "hard_set_position" INTEGER,
    ADD CHECK (("hard_set_id" IS NULL) = ("hard_set_position" IS NULL)),
    ADD CHECK ("hard_set_position" BETWEEN 0 AND 19);

ALTER TABLE "memes"
    ADD COLUMN "hard_set_id" UUID REFERENCES "hard_sets" ("id") ON DELETE RESTRICT ON UPDATE CASCADE,
    ADD COLUMN "hard_set_position" INTEGER,
    ADD CHECK (("hard_set_id" IS NULL) = ("hard_set_position" IS NULL)),
    ADD CHECK ("hard_set_position" BETWEEN 0 AND 19);

CREATE UNIQUE INDEX "uploads_hard_set_id_hard_set_position_key" ON "uploads" ("hard_set_id", "hard_set_position");
CREATE UNIQUE INDEX "memes_hard_set_id_hard_set_position_key" ON "memes" ("hard_set_id", "hard_set_position");

ALTER TYPE "PostKind" ADD VALUE 'reel';
ALTER TABLE "posts"
    ADD COLUMN "slide_seconds" INTEGER CHECK ("slide_seconds" BETWEEN 2 AND 10),
    ADD COLUMN "finish_in_instagram" BOOLEAN NOT NULL DEFAULT false;
