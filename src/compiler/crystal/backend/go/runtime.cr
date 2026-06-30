module Crystal
  class GoBackend < Backend
    # Provides the Go runtime source code that is written to runtime/runtime.go.
    # This runtime bridges Crystal concurrency primitives to Go stdlib.
    class Runtime
      def self.source : String
        <<-GO
          package runtime

          import (
            "fmt"
            "sync"
          )

          func IgnoreNil() {}

          func SprintfLine(args ...any) string {
            return fmt.Sprintln(args...)
          }

          type Channel[T any] chan T
          type Mutex = sync.Mutex
          type ConditionVariable struct {
            cond *sync.Cond
          }

          func NewChannel[T any]() Channel[T] {
            return make(chan T)
          }

          func ChannelSend[T any](ch Channel[T], value T) {
            ch <- value
          }

          func ChannelReceive[T any](ch Channel[T]) T {
            return <-ch
          }

          func ChannelClose[T any](ch Channel[T]) {
            close(ch)
          }

          func NewMutex() *Mutex {
            return &Mutex{}
          }

          func NewConditionVariable(m *Mutex) *ConditionVariable {
            return &ConditionVariable{cond: sync.NewCond(m)}
          }

          func MutexLock(m *Mutex) {
            m.Lock()
          }

          func MutexUnlock(m *Mutex) {
            m.Unlock()
          }

          func MutexSynchronize(m *Mutex, fn func()) {
            m.Lock()
            defer m.Unlock()
            fn()
          }

          func ConditionVariableWait(cv *ConditionVariable) {
            cv.cond.Wait()
          }

          func ConditionVariableSignal(cv *ConditionVariable) {
            cv.cond.Signal()
          }

          func ConditionVariableBroadcast(cv *ConditionVariable) {
            cv.cond.Broadcast()
          }
        GO
      end
    end
  end
end
