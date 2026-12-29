package executor

import (
	"context"
	"time"

	"github.com/pkg/errors"
)

type RetryableExecuteFunc func() error
type ConditionMet func() bool

type ExecuteAndWaitForCondition struct {
	RetryableExecuteFunc RetryableExecuteFunc
	ConditionMetFunc     ConditionMet
	Tick                 time.Duration
	Timeout              time.Duration
}

func (e ExecuteAndWaitForCondition) Do() error {
	ctx, cancel := context.WithTimeout(context.Background(), e.Timeout)
	defer cancel()

	ticker := time.NewTicker(e.Tick)
	defer ticker.Stop()

	var execErr error
	for {
		execErr = e.RetryableExecuteFunc()
		if execErr == nil {
			break
		}

		select {
		case <-ticker.C:
			continue
		case <-ctx.Done():
			return errors.Wrap(execErr, "timed out waiting for exec to succeed")
		}
	}

	for {
		if e.ConditionMetFunc() {
			return nil
		}

		select {
		case <-ticker.C:
			continue
		case <-ctx.Done():
			return errors.New("Condition not met")
		}
	}
}
