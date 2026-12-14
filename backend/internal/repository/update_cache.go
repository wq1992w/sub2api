package repository

import (
	"context"
	"time"

	"github.com/Wei-Shaw/sub2api/internal/service"
	"github.com/redis/go-redis/v9"
)

const updateCacheKey = "update:latest"

type updateCache struct {
	rdb *redis.Client
	key string
}

func NewUpdateCache(rdb *redis.Client) service.UpdateCache {
	key := updateCacheKey
	if repo := service.UpdateReleaseRepository(); repo != "Wei-Shaw/sub2api" {
		key += ":" + repo
	}
	return &updateCache{rdb: rdb, key: key}
}

func (c *updateCache) GetUpdateInfo(ctx context.Context) (string, error) {
	return c.rdb.Get(ctx, c.key).Result()
}

func (c *updateCache) SetUpdateInfo(ctx context.Context, data string, ttl time.Duration) error {
	return c.rdb.Set(ctx, c.key, data, ttl).Err()
}
